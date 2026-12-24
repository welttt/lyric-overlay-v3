# LyricOverlay - cinematic lyric overlay for Windows 10/11
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$logFile = Join-Path $root 'error.log'
function Write-Log($msg) { try { Add-Content -LiteralPath $logFile -Value ("{0} {1}" -f (Get-Date -Format s), $msg) } catch {} }

try {
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing, System.Runtime.WindowsRuntime
try { Add-Type -AssemblyName System.Web.Extensions } catch { }   # fast JSON reader for lyric search results
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'LyricOverlaySingle', [ref]$created)
if (-not $created) { [void][System.Windows.MessageBox]::Show('LyricOverlay sudah berjalan (lihat ikon di system tray).'); return }

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class Native {
    // h 0..360, s and v 0..1
    public static byte[] HsvToRgb(double h, double s, double v) {
        byte[] rgb = new byte[3];
        int[] n = { 5, 3, 1 };
        for (int i = 0; i < 3; i++) {
            double k = (n[i] + h / 60.0) % 6.0;
            double c = v - v * s * Math.Max(0.0, Math.Min(1.0, Math.Min(k, 4.0 - k)));
            rgb[i] = (byte)Math.Round(255.0 * c);
        }
        return rgb;
    }
    public static double[] RgbToHsv(byte r, byte g, byte b) {
        double max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b)), d = max - min, h = 0;
        if (d > 0) {
            if (max == r) h = 60.0 * (((g - b) / d + 6.0) % 6.0);
            else if (max == g) h = 60.0 * ((b - r) / d + 2.0);
            else h = 60.0 * ((r - g) / d + 4.0);
        }
        return new double[] { h, max > 0 ? d / max : 0, max / 255.0 };
    }
    // BGRA pixels of the colour wheel
    public static byte[] Wheel(int size) {
        byte[] px = new byte[size * size * 4];
        double c = (size - 1) / 2.0, radius = size / 2.0 - 1.0;
        for (int y = 0; y < size; y++)
            for (int x = 0; x < size; x++) {
                double dx = x - c, dy = y - c, d = Math.Sqrt(dx * dx + dy * dy);
                double h = (Math.Atan2(dy, dx) * 180.0 / Math.PI + 360.0) % 360.0;
                byte[] rgb = HsvToRgb(h, Math.Min(1.0, d / radius), 1.0);
                int i = (y * size + x) * 4;
                px[i] = rgb[2]; px[i + 1] = rgb[1]; px[i + 2] = rgb[0];
                px[i + 3] = (byte)(255.0 * Math.Max(0.0, Math.Min(1.0, radius - d + 0.5)));
            }
        return px;
    }
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int value, int size);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
    // low-impact mode: efficiency cores / EcoQoS, so the overlay never takes CPU time from a game
    [StructLayout(LayoutKind.Sequential)] public struct PowerThrottle { public uint Version; public uint ControlMask; public uint StateMask; }
    [DllImport("kernel32.dll")] static extern bool SetProcessInformation(IntPtr h, int cls, ref PowerThrottle info, int size);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr h);
    public static void Eco() {
        PowerThrottle t = new PowerThrottle(); t.Version = 1; t.ControlMask = 1; t.StateMask = 1;
        SetProcessInformation(GetCurrentProcess(), 4, ref t, Marshal.SizeOf(typeof(PowerThrottle)));
    }
    // free garbage and give unused pages back to Windows
    public static void Trim() {
        GC.Collect(2, GCCollectionMode.Forced, true);
        EmptyWorkingSet(GetCurrentProcess());
    }
}
"@
$console = [Native]::GetConsoleWindow()
if ($console -ne [IntPtr]::Zero) { [void][Native]::ShowWindow($console, 0) }
[void][Native]::SetCurrentProcessExplicitAppUserModelID('LyricOverlay.App')

# ---------- Windows media session (Spotify, browser, dll) ----------
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IInputStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
$script:asTaskCache = @{}
function Await($op, [type]$type) {
    $method = $script:asTaskCache[$type.FullName]
    if ($null -eq $method) { $method = $asTask.MakeGenericMethod($type); $script:asTaskCache[$type.FullName] = $method }
    $task = $method.Invoke($null, @($op))
    if (-not $task.Wait(2000)) { throw 'media session timeout' }
    $task.Result
}
$manager = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])

# ---------- Window ----------
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True"
        ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize">
  <Window.Resources>
    <SolidColorBrush x:Key="EditAccent" Color="#FF4C8DFF"/>
  </Window.Resources>
  <Grid x:Name="Root">
    <Grid x:Name="EditBack" Visibility="Collapsed" IsHitTestVisible="False">
      <Rectangle Margin="2" RadiusX="16" RadiusY="16" Stroke="{DynamicResource EditAccent}" StrokeThickness="2" StrokeDashArray="5 4"/>
      <Border Background="#F2171920" CornerRadius="10" Padding="10,5" Margin="12" HorizontalAlignment="Left" VerticalAlignment="Top">
        <StackPanel Orientation="Horizontal">
          <Ellipse Width="8" Height="8" Fill="{DynamicResource EditAccent}" VerticalAlignment="Center" Margin="0,0,7,0"/>
          <TextBlock Text="Area lirik" Foreground="White" FontSize="12" FontWeight="SemiBold"/>
        </StackPanel>
      </Border>
    </Grid>
    <Border x:Name="Shade">
      <Border.Background>
        <RadialGradientBrush Center="0.5,0.5" GradientOrigin="0.5,0.5" RadiusX="0.55" RadiusY="0.5">
          <GradientStop Color="#99000000" Offset="0"/>
          <GradientStop Color="#00000000" Offset="1"/>
        </RadialGradientBrush>
      </Border.Background>
    </Border>
    <Canvas x:Name="Fx" IsHitTestVisible="False" ClipToBounds="True"/>
    <Canvas x:Name="Burst" IsHitTestVisible="False" ClipToBounds="True"/>
    <Grid x:Name="Trail" IsHitTestVisible="False"/>
    <Border x:Name="PicBack" Visibility="Collapsed" IsHitTestVisible="False" HorizontalAlignment="Center" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5" CornerRadius="20"/>
    <Viewbox StretchDirection="DownOnly" VerticalAlignment="Center">
    <Border x:Name="GlassPanel" VerticalAlignment="Center" Margin="10,0" CornerRadius="30" BorderThickness="1.2" Padding="10,14">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
          <GradientStop Color="#55FFFFFF" Offset="0"/>
          <GradientStop Color="#33181826" Offset="0.45"/>
          <GradientStop Color="#40FFFFFF" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Border.BorderBrush>
        <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
          <GradientStop Color="#CCFFFFFF" Offset="0"/>
          <GradientStop Color="#22FFFFFF" Offset="0.5"/>
          <GradientStop Color="#88FFFFFF" Offset="1"/>
        </LinearGradientBrush>
      </Border.BorderBrush>
    <StackPanel>
      <TextBlock x:Name="Info" HorizontalAlignment="Center" TextWrapping="Wrap" TextAlignment="Center" Foreground="#B0FFFFFF" FontSize="15" Margin="0,0,0,12">
        <TextBlock.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="6" ShadowDepth="1" Color="Black"/></TextBlock.Effect>
      </TextBlock>
      <Grid x:Name="PicRow">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <StackPanel x:Name="Stage" Grid.Row="1" RenderTransformOrigin="0.5,0.5">
        <Viewbox x:Name="Float" StretchDirection="DownOnly" HorizontalAlignment="Center" RenderTransformOrigin="0.5,0.5">
          <Grid x:Name="TextStack">
          <TextBlock x:Name="Main" FontSize="46" TextWrapping="Wrap" TextAlignment="Center">
            <TextBlock.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="18" ShadowDepth="0" Color="Black" Opacity="1"/></TextBlock.Effect>
          </TextBlock>
          </Grid>
        </Viewbox>
      </StackPanel>
      <Border x:Name="Pic" Grid.Row="1" Visibility="Collapsed" IsHitTestVisible="False" HorizontalAlignment="Center" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5" Width="110" Height="110" CornerRadius="20" BorderBrush="#CCFFFFFF" BorderThickness="2" Panel.ZIndex="5"/>
      </Grid>
      <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Center" Margin="0,10,0,0">
        <TextBlock x:Name="Next" FontSize="22" Foreground="#80FFFFFF">
          <TextBlock.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="8" ShadowDepth="1" Color="Black"/></TextBlock.Effect>
        </TextBlock>
      </Viewbox>
    </StackPanel>
    </Border>
    </Viewbox>
    <Canvas x:Name="Collage" IsHitTestVisible="False" Visibility="Collapsed" HorizontalAlignment="Center" VerticalAlignment="Center"/>
    <Canvas x:Name="ScenePad" Visibility="Collapsed">
      <TextBlock x:Name="SceneLabel" Foreground="White" Background="#F2171920" Padding="10,4" FontSize="12" FontWeight="SemiBold" IsHitTestVisible="False"/>
      <Thumb x:Name="SceneMove" Cursor="SizeAll">
        <Thumb.Template>
          <ControlTemplate TargetType="Thumb">
            <Grid Background="#14FFFFFF">
              <Rectangle RadiusX="10" RadiusY="10" Stroke="#FF5BD0FF" StrokeThickness="2" StrokeDashArray="5 4"/>
            </Grid>
          </ControlTemplate>
        </Thumb.Template>
      </Thumb>
      <Thumb x:Name="SceneGrip" Width="24" Height="24" Cursor="SizeNWSE">
        <Thumb.Template>
          <ControlTemplate TargetType="Thumb"><Ellipse Fill="White" Stroke="#FF5BD0FF" StrokeThickness="5"/></ControlTemplate>
        </Thumb.Template>
      </Thumb>
      <Thumb x:Name="SceneGripH" Width="56" Height="16" Cursor="SizeNS">
        <Thumb.Template>
          <ControlTemplate TargetType="Thumb"><Border Background="White" BorderBrush="#FF5BD0FF" BorderThickness="4" CornerRadius="8"/></ControlTemplate>
        </Thumb.Template>
      </Thumb>
    </Canvas>
    <Grid x:Name="EditFrame" Visibility="Collapsed">
      <Thumb x:Name="Grip" Width="30" Height="30" Margin="0,0,6,6" HorizontalAlignment="Right" VerticalAlignment="Bottom" Cursor="SizeNWSE">
        <Thumb.Template>
          <ControlTemplate TargetType="Thumb">
            <Grid>
              <Ellipse Fill="White" Stroke="{DynamicResource EditAccent}" StrokeThickness="3"/>
              <Path Data="M10,10 L20,20 M10,15 L10,10 L15,10 M15,20 L20,20 L20,15" Stroke="#FF171920" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
            </Grid>
          </ControlTemplate>
        </Thumb.Template>
      </Thumb>
    </Grid>
  </Grid>
</Window>
"@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$shade = $window.FindName('Shade'); $info = $window.FindName('Info'); $stage = $window.FindName('Stage')
$main = $window.FindName('Main'); $next = $window.FindName('Next')
$picRow = $window.FindName('PicRow'); $picEl = $window.FindName('Pic'); $picBack = $window.FindName('PicBack')

$glassPanel = $window.FindName('GlassPanel')
$editFrame = $window.FindName('EditFrame'); $editBack = $window.FindName('EditBack'); $rootGrid = $window.FindName('Root')

$screenW = [System.Windows.SystemParameters]::PrimaryScreenWidth
$screenH = [System.Windows.SystemParameters]::PrimaryScreenHeight

# ---------- Music card ----------
[xml]$cardXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True"
        ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" Width="360" Height="124" FontFamily="Segoe UI Variable Text, Segoe UI">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Width" Value="34"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bg" Background="Transparent" CornerRadius="15">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bg" Property="Background" Value="#33FFFFFF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bg" Property="Background" Value="#55FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border x:Name="Card" CornerRadius="18" BorderThickness="1" BorderBrush="#26FFFFFF" Padding="12">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop x:Name="CardA" Color="#D9575B72" Offset="0"/>
        <GradientStop x:Name="CardB" Color="#C41C1C28" Offset="0.45"/>
        <GradientStop x:Name="CardC" Color="#CC3A3450" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Grid x:Name="CardGrid" VerticalAlignment="Center">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid x:Name="ArtHost" Grid.Column="0" Grid.Row="0" Grid.RowSpan="2" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="0,0,2,0" Width="96" Height="96">
        <Border x:Name="Art" Width="86" Height="86" CornerRadius="14" Background="#FF2A2633" HorizontalAlignment="Left">
        <TextBlock x:Name="ArtIcon" Text="&#xE8D6;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="30" Foreground="#80FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
        <Grid x:Name="Disc" Width="92" Height="92" HorizontalAlignment="Left" RenderTransformOrigin="0.5,0.5">
          <Grid.RenderTransform><RotateTransform/></Grid.RenderTransform>
          <Ellipse Fill="#FF101014" Stroke="#66FFFFFF" StrokeThickness="1"/>
          <Ellipse Margin="5" Stroke="#FF34343C" StrokeThickness="1"/>
          <Ellipse Margin="10" Stroke="#FF2A2A32" StrokeThickness="1"/>
          <Ellipse Margin="15" Stroke="#FF34343C" StrokeThickness="1"/>
          <Path Data="M14,46 A32,32 0 0 1 46,14" Stroke="#55FFFFFF" StrokeThickness="5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Path Data="M78,46 A32,32 0 0 1 46,78" Stroke="#30FFFFFF" StrokeThickness="5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Ellipse x:Name="Label" Width="48" Height="48" Fill="#FF6A4C93"/>
          <Ellipse Width="8" Height="8" Fill="#FFEDEDF2" Stroke="#FF101014"/>
        </Grid>
        <Path x:Name="Arm" Data="M90,4 L90,30 L72,50" Stroke="#FFD8D8E0" StrokeThickness="3" StrokeStartLineCap="Round" StrokeEndLineCap="Triangle"/>
      </Grid>
      <StackPanel x:Name="Info" Grid.Column="1" Grid.Row="0" VerticalAlignment="Center">
        <TextBlock x:Name="Title" Text="Belum ada musik" Foreground="White" FontSize="15" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="Artist" Text="Putar lagu dulu" Foreground="#99FFFFFF" FontSize="12" TextTrimming="CharacterEllipsis"/>
        <Grid x:Name="Track" Height="4" Margin="0,8,0,2" Width="226" HorizontalAlignment="Left">
          <Border Background="#33FFFFFF" CornerRadius="2"/>
          <Border x:Name="Bar" Background="#FFFFD27A" CornerRadius="2" Width="0" HorizontalAlignment="Left"/>
        </Grid>
        <TextBlock x:Name="Time" Text="0:00 / 0:00" Foreground="#80FFFFFF" FontSize="10"/>
      </StackPanel>
      <StackPanel x:Name="Btns" Orientation="Horizontal" Grid.Column="1" Grid.Row="1" VerticalAlignment="Center">
        <Button x:Name="Prev" Content="&#xE892;"/>
        <Grid Margin="4,0">
          <Ellipse Width="30" Height="30" Fill="#28808080" IsHitTestVisible="False" Visibility="{Binding Visibility, ElementName=Play}"/>
          <Button x:Name="Play" Content="&#xE768;" Width="30"/>
        </Grid>
        <Button x:Name="NextSong" Content="&#xE893;"/>
        <Button x:Name="Gear" Content="&#xE713;" Margin="56,0,0,0"/>
      </StackPanel>
    </Grid>
  </Border>
</Window>
"@
$card = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $cardXaml))
$cardUi = @{}
foreach ($n in 'Card', 'CardGrid', 'ArtHost', 'Info', 'Btns', 'Track', 'Art', 'ArtIcon', 'Title', 'Artist', 'Bar', 'Time', 'Disc', 'Label', 'Arm', 'CardA', 'CardB', 'CardC', 'Prev', 'Play', 'NextSong', 'Gear') { $cardUi[$n] = $card.FindName($n) }

# ---------- Settings ----------
$cfgFile = Join-Path $root 'settings.json'
$cfg = @{ genreAuto = $false; genreFont = $false; eco = $true; perfVer = 1; fxFps = 20; motionFps = 24; animFps = 45; drawFps = 20
    hiJump = 0; jumpHeight = 45; jumpTime = 380; jumpScale = 130; hiGlow = $true; hiGlowSize = 14; jumpGlowColor = $null; hiInkColor = $null
    weight = 0; textCase = 0; glowSize = 18; glowPower = 100; shadowColor = '#FF000000'; nextColor = '#80FFFFFF'; infoColor = '#B0FFFFFF'; shadeColor = '#99000000'; depthColor = $null
    hiMode = 0; hiColor = '#FFFFFFFF'; style = 0; size = 46; offset = 0.0; shade = $true; width = 60; lyrics = $true; card = $true; cardClick = $true; preset = 0; fxCode = $true; fxShapes = $true; anim = 'auto'; rotX = 0; rotY = 0; rotZ = 0; fov = 70; motionPower = 100; motionSpeed = 100
    gradient = $false; gradMove = $false; grad2 = '#FFFF5FA2'; grad3 = '#FF7C5CFF'; gradAngle = 0
    vinyl = $true; discSpeed = 100; cardAlpha = 85; cardTop = '#FF575B72'; cardBottom = '#FF1C1C28'; cardText = '#FFFFFFFF'; cardAccent = $null
    uiTop = '#FF111317'; uiBottom = '#FF1A1D23'; uiAccent = '#FF4C8DFF'; uiTheme = 'Gelap'; uiRadius = 0
    cardLayout = 0; cardArt = 0; cardCorner = 1; cardLook = 0
    outline = $false; outlineSize = 3; outlineColor = '#FF000000'; moveMode = 0; moveEvery = 1; moveTime = 800; spots = @(1, 3, 4, 5, 7); arrows = $true; autoPersp = $true; autoPerspPower = 100
    text3d = 0; depth = 8; angle3d = 45; trail = $false; wobble = $false; showInfo = $true; showNext = $true; cardArtist = $true
    font = ''; bold = $false; italic = $false; glass = $false; motion = 0; rainbow = $false
    color = $null; color2 = '#FFFFFFFF'; colorFx = $null; height = 40; textX = 100; textY = 100; line = 100; stack = $false; strength = 100; speed = 100
    igHeight = 230; igSize = 100; igX = 0; igY = 0; liqPower = 100; liqBlobs = $true; colSafe = $true; colGap = 100; colSize = 100; colVar = 100; colDir = 0; colAlign = 0; autoColor = $false; pic = $false; picSource = 0; picLayout = 0; picShape = 0; picAnim = 0; picMotion = 0; picSize = 110; picDelay = 0; picAlpha = 100; picBorder = $true; picShadow = $true
    lyricX = $null; lyricY = $null; cardX = $null; cardY = $null
    hotkeys = @{}; pvShow = $true; pvLoop = $true; pvHover = $true; cardAnim = 1; cardAnimSpeed = 100 }
if (Test-Path -LiteralPath $cfgFile) {
    try {
        $saved = Get-Content -LiteralPath $cfgFile -Raw | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) { $cfg[$p.Name] = $p.Value }
        # settings that still hold the old default frame rates move to the lighter ones, once
        if (-not ($saved.PSObject.Properties.Name -contains 'perfVer') -and [int]$cfg.fxFps -eq 30 -and [int]$cfg.motionFps -eq 30 -and [int]$cfg.animFps -eq 60) { $cfg.fxFps = 20; $cfg.motionFps = 24; $cfg.animFps = 45 }
        # settings saved by the old glass look: start from the new default theme
        if (-not ($saved.PSObject.Properties.Name -contains 'uiTheme')) { $cfg.uiTheme = 'Gelap'; $cfg.uiTop = '#FF111317'; $cfg.uiBottom = '#FF1A1D23'; $cfg.uiAccent = '#FF4C8DFF'; $cfg.uiRadius = 0 }
    } catch { Write-Log "settings: $_" }
}
if ($cfg.anim -isnot [string]) { $cfg.anim = 'auto' }
# low-impact mode (set "eco": false in settings.json to turn it off)
if ($cfg.eco) {
    try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch { }
    try { [Native]::Eco() } catch { }
}
$script:uptime = [System.Diagnostics.Stopwatch]::StartNew()
try {
    [System.Windows.Media.Animation.Timeline]::DesiredFrameRateProperty.OverrideMetadata([System.Windows.Media.Animation.Timeline],
        (New-Object System.Windows.FrameworkPropertyMetadata -ArgumentList ([Nullable[int]]([Math]::Max(15, [Math]::Min(144, [int]$cfg.animFps))))))
} catch { Write-Log "frame rate: $_" }
$script:blurEnd = 0
$script:cfgDirty = $false
function Save-ConfigNow {
    $script:cfgDirty = $false
    try { $cfg | ConvertTo-Json | Set-Content -LiteralPath $cfgFile } catch { Write-Log "save: $_" }
}
# the file is written once, shortly after the last change (a slider drag no longer writes the disk on every step)
$script:cfgTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:cfgTimer.Interval = [TimeSpan]::FromMilliseconds(600)
$script:cfgTimer.Add_Tick({ $script:cfgTimer.Stop(); Save-ConfigNow })
function Save-Config { $script:cfgDirty = $true; $script:cfgTimer.Stop(); $script:cfgTimer.Start() }
$script:editing = $false
$script:settingsWin = $null

$styles = @(
    @{ name = 'Cinema Gold'; font = 'Georgia';      italic = $true;  color = '#FFFFD27A' },
    @{ name = 'Neon Cyan';   font = 'Segoe UI';     italic = $false; color = '#FF4DF3FF' },
    @{ name = 'Sakura';      font = 'Segoe Script'; italic = $false; color = '#FFFF8FC0' },
    @{ name = 'Trailer';     font = 'Impact';       italic = $false; color = '#FFFF5A4D' },
    @{ name = 'Piksel';      font = 'LO Piksel';    italic = $false; color = '#FFFFFFFF' },
    @{ name = 'Poster';      font = 'Anton';        italic = $false; color = '#FFFFE14D' },
    @{ name = 'Tebal';       font = 'Archivo Black'; italic = $false; color = '#FFFF7A3D' },
    @{ name = 'Buku';        font = 'Crimson Text'; italic = $true;  color = '#FFF3E6C8' },
    @{ name = 'Komik';       font = 'Comic Relief'; italic = $false; color = '#FF7CFF6B' },
    @{ name = 'Bebas';       font = 'Bebas Neue';   italic = $false; color = '#FFFFFFFF' },
    @{ name = 'Pacifico';    font = 'Pacifico';     italic = $false; color = '#FFFFA8D8' },
    @{ name = 'Lobster';     font = 'Lobster';      italic = $false; color = '#FFFFC857' },
    @{ name = 'Arcade';      font = 'Press Start 2P'; italic = $false; color = '#FF5CFF9D' },
    @{ name = 'Righteous';   font = 'Righteous';    italic = $false; color = '#FF6CC8FF' },
    @{ name = 'Bangers';     font = 'Bangers';      italic = $false; color = '#FFFFE14D' },
    @{ name = 'Monoton';     font = 'Monoton';      italic = $false; color = '#FFFF4DB8' },
    @{ name = 'Bungee';      font = 'Bungee';       italic = $false; color = '#FFFF9A3D' },
    @{ name = 'Futuristik';  font = 'Audiowide';    italic = $false; color = '#FF7CF4FF' },
    @{ name = 'Staatliches'; font = 'Staatliches';  italic = $false; color = '#FFF5F5F5' },
    @{ name = 'Horor';       font = 'Creepster';    italic = $false; color = '#FFFF3B3B' },
    @{ name = 'Poppins'; font = 'Poppins'; italic = $false; color = '#FFFFB3C7' },
    @{ name = 'Montserrat'; font = 'Montserrat'; italic = $false; color = '#FF8AE6FF' },
    @{ name = 'Elegan'; font = 'Lora'; italic = $false; color = '#FFF6D8A8' },
    @{ name = 'Slab'; font = 'Bitter'; italic = $false; color = '#FFFFD166' },
    @{ name = 'Bersih'; font = 'Inter'; italic = $false; color = '#FFFFFFFF' },
    @{ name = 'Santai'; font = 'DM Sans'; italic = $false; color = '#FFB8F28F' },
    @{ name = 'Kaligrafi'; font = 'TeX Gyre Chorus'; italic = $false; color = '#FFFFC6E0' },
    @{ name = 'Geometri'; font = 'TeX Gyre Adventor'; italic = $false; color = '#FFC3B5FF' }
)

# Lyric text = hidden head + sung part + unsung part + hidden tail
$fillBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Colors]::Gold)
$dimBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Colors]::White)
$runs = foreach ($brush in [System.Windows.Media.Brushes]::Transparent, $fillBrush, $dimBrush, [System.Windows.Media.Brushes]::Transparent) {
    $run = New-Object System.Windows.Documents.Run
    $run.Foreground = $brush
    [void]$main.Inlines.Add($run)
    $run
}
# typewriter caret: a thin underline drawn under the next (still hidden) letter
$caretRun = New-Object System.Windows.Documents.Run
$caretRun.Foreground = [System.Windows.Media.Brushes]::Transparent
$caretLine = New-Object System.Windows.TextDecoration
$caretLine.Location = 'Underline'
$caretLine.Pen = New-Object System.Windows.Media.Pen($fillBrush, 2)
$caretLine.PenThicknessUnit = 'FontRecommended'
$caretLines = New-Object System.Windows.TextDecorationCollection
[void]$caretLines.Add($caretLine)
$caretRun.TextDecorations = $caretLines
[void]$main.Inlines.InsertBefore($main.Inlines.LastInline, $caretRun)
$script:caret = $false
# highlight runs sit between the sung and the unsung part: (word before the letter) (the letter) (word after the letter)
$hiRuns = @()
$previous = $runs[1]
for ($i = 0; $i -lt 3; $i++) {
    $r = New-Object System.Windows.Documents.Run
    $main.Inlines.InsertAfter($previous, $r)
    $hiRuns += $r
    $previous = $r
}
# hold run: letters that already left the highlight but whose jumping copy is still in the air stay invisible here
$holdRun = New-Object System.Windows.Documents.Run
$holdRun.Foreground = [System.Windows.Media.Brushes]::Transparent
[void]$main.Inlines.InsertAfter($runs[1], $holdRun)
$script:hiSpec = $null
$script:hiHue = -1
$script:hiShown = $false
# ---------- 3D text: copies of the line stacked behind the real one ----------
$textStack = $window.FindName('TextStack')
$types3d = 'Datar', 'Timbul', 'Menjorok ke belakang', 'Bayangan panjang', 'Neon 3D', 'Retro', 'Emas tebal', 'Gema kedalaman'
$layers = @(for ($i = 14; $i -ge 1; $i--) {
    $block = New-Object System.Windows.Controls.TextBlock
    $block.TextWrapping = 'Wrap'
    $block.TextAlignment = 'Center'
    $block.Visibility = 'Collapsed'
    $parts = foreach ($hidden in $true, $false, $true) {
        $run = New-Object System.Windows.Documents.Run
        if ($hidden) { $run.Foreground = [System.Windows.Media.Brushes]::Transparent }
        [void]$block.Inlines.Add($run)
        $run
    }
    $scale = New-Object System.Windows.Media.ScaleTransform
    $shift = New-Object System.Windows.Media.TranslateTransform
    $wob = New-Object System.Windows.Media.TranslateTransform
    $chain = New-Object System.Windows.Media.TransformGroup
    foreach ($t in $scale, $shift, $wob) { $chain.Children.Add($t) }
    $block.RenderTransform = $chain
    $block.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    # deepest layer first so nearer layers are drawn on top of it
    $textStack.Children.Insert($textStack.Children.Count - 1, $block)
    [pscustomobject]@{ level = $i; block = $block; runs = $parts; scale = $scale; shift = $shift; wob = $wob }
})

$edges = @(for ($i = 0; $i -lt 16; $i++) {
    $block = New-Object System.Windows.Controls.TextBlock
    $block.TextWrapping = 'Wrap'
    $block.TextAlignment = 'Center'
    $block.Visibility = 'Collapsed'
    $parts = foreach ($hidden in $true, $false, $true) {
        $run = New-Object System.Windows.Documents.Run
        if ($hidden) { $run.Foreground = [System.Windows.Media.Brushes]::Transparent }
        [void]$block.Inlines.Add($run)
        $run
    }
    $shift = New-Object System.Windows.Media.TranslateTransform
    $block.RenderTransform = $shift
    $textStack.Children.Insert($textStack.Children.Count - 1, $block)
    [pscustomobject]@{ angle = 2 * [Math]::PI * $i / 16; block = $block; runs = $parts; shift = $shift }
})
$script:allLayers = @($layers) + @($edges)

# ---------- jumping letter ----------
# The letter that is being sung gets a copy that hops above the line. The copies live in a small pool of
# five text blocks that are reused (nothing is created while singing), positioned from one hidden probe
# block that is laid out once per line.
$jumpStyles = 'Mati', 'Lompat', 'Pantul ganda', 'Salto', 'Zoom pop', 'Goyang', 'Pegas', 'Jatuh memantul', 'Melayang halus', 'Koin', 'Karet'
$script:easeSet = @{}
foreach ($pair in @(@('cubicOut', 'CubicEase', 'EaseOut'), @('cubicIn', 'CubicEase', 'EaseIn'), @('sine', 'SineEase', 'EaseInOut'), @('bounce', 'BounceEase', 'EaseOut'), @('elastic', 'ElasticEase', 'EaseOut'), @('back', 'BackEase', 'EaseOut'))) {
    $easing = New-Object ('System.Windows.Media.Animation.' + $pair[1])
    $easing.EasingMode = $pair[2]
    $easing.Freeze()
    $script:easeSet[$pair[0]] = $easing
}
$jumpProbe = New-Object System.Windows.Controls.TextBlock
$jumpProbe.TextWrapping = 'Wrap'
$jumpProbe.TextAlignment = 'Center'
$jumpProbe.Visibility = 'Hidden'
$jumpProbe.IsHitTestVisible = $false
$probeRun = New-Object System.Windows.Documents.Run
[void]$jumpProbe.Inlines.Add($probeRun)
$textStack.Children.Insert(0, $jumpProbe)
$jumpLayer = New-Object System.Windows.Controls.Canvas
$jumpLayer.HorizontalAlignment = 'Left'
$jumpLayer.VerticalAlignment = 'Top'
$jumpLayer.IsHitTestVisible = $false
$jumpScaleT = New-Object System.Windows.Media.ScaleTransform
$jumpLayer.RenderTransform = $jumpScaleT
[void]$textStack.Children.Add($jumpLayer)
$jumpBlocks = @(for ($i = 0; $i -lt 5; $i++) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.TextAlignment = 'Center'
    $tb.TextWrapping = 'NoWrap'
    $tb.Visibility = 'Collapsed'
    $tb.IsHitTestVisible = $false
    $sc = New-Object System.Windows.Media.ScaleTransform
    $ro = New-Object System.Windows.Media.RotateTransform
    $mv = New-Object System.Windows.Media.TranslateTransform
    $chain = New-Object System.Windows.Media.TransformGroup
    foreach ($t in $sc, $ro, $mv) { [void]$chain.Children.Add($t) }
    $tb.RenderTransform = $chain
    $tb.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    [void]$jumpLayer.Children.Add($tb)
    [pscustomobject]@{ tb = $tb; scale = $sc; rot = $ro; move = $mv; index = -1; born = [long]0; expire = [long]0; alive = $false }
})
$script:jumpOn = $false
$script:jumpHold = -1
$script:jumpLive = $false
$script:jumpNext = 0
$script:lastLi = -1
$script:probeDirty = $true
$script:rectCache = @{}
$script:isCollage = $false
$script:igHistory = New-Object System.Collections.ArrayList   # comments of the Instagram animation
$script:vsHistory = New-Object System.Collections.ArrayList   # lines of the VS Code animation
$script:scene = $null          # the Instagram / VS Code scene that is on screen: @{ vb; child; kind }
$script:sceneStatic = $false   # edit mode: scenes are built in their final state at once (no typing), so they can be dragged
$script:sceneText = ''; $script:sceneSpec = $null; $script:sceneAnim = $null
$script:vsBase = 0     # lines that were cut off the top of the history
$script:vsLang = ''    # language of the VS Code file of this song
$script:lineSecs = 4.0   # length of the line on screen (the Instagram animation fits itself into it)
$script:jumpBrush = $null
$script:jumpRainbow = $null
$script:jumpFx = $null

# copy the look of the lyric to the probe; the hop layer follows the width / height scale of the text
function Sync-Probe {
    foreach ($property in 'FontFamily', 'FontSize', 'FontStyle', 'FontWeight', 'Width', 'LineHeight', 'LineStackingStrategy', 'LayoutTransform') {
        $jumpProbe.$property = $main.$property
    }
    $jumpScaleT.ScaleX = [double]$cfg.textX / 100
    $jumpScaleT.ScaleY = [double]$cfg.textY / 100
    $probeRun.Text = [string]$script:target
    $script:rectCache = @{}
    $script:probeDirty = $true
}
function Clear-Jump {
    foreach ($b in $jumpBlocks) { $b.alive = $false; $b.expire = [long]0; $b.index = -1; $b.tb.Visibility = 'Collapsed' }
    $script:jumpHold = -1
    $script:jumpLive = $false
    $script:lastLi = -1
}
# x, y, width, height of one letter of the current line (laid out once, then cached)
function Get-GlyphRect([int]$i) {
    if ($script:rectCache.ContainsKey($i)) { return $script:rectCache[$i] }
    $result = $null
    try {
        if ($script:probeDirty) { $jumpProbe.UpdateLayout(); $script:probeDirty = $false }
        $start = $probeRun.ContentStart
        $forward = [System.Windows.Documents.LogicalDirection]::Forward
        $backward = [System.Windows.Documents.LogicalDirection]::Backward
        $r1 = $start.GetPositionAtOffset($i, $forward).GetCharacterRect($forward)
        $r2 = $start.GetPositionAtOffset($i + 1, $forward).GetCharacterRect($backward)
        if (-not $r1.IsEmpty -and $r1.Height -gt 0) {
            $w = $r2.X - $r1.X
            if ($r2.IsEmpty -or [Math]::Abs($r2.Y - $r1.Y) -gt 2 -or $w -lt 2) { $w = $main.FontSize * 0.6 }
            $result = @($r1.X, $r1.Y, $w, $r1.Height)
        }
    } catch { }
    if ($null -ne $result) { $script:rectCache[$i] = $result }
    $result
}
function New-Keys($times, $values, $eases, [int]$ms) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    for ($i = 0; $i -lt $times.Count; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms * [double]$times[$i]))
        $frame = New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame([double]$values[$i], $time)
        if ($null -ne $eases[$i]) { $frame.EasingFunction = $eases[$i] }
        [void]$a.KeyFrames.Add($frame)
    }
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [int]$cfg.animFps)
    $a
}
# one hashtable per property: t = times (0..1), v = values, e = easing of the way to each value
function Get-JumpSpec([int]$style, [double]$h, [double]$s) {
    $z = $script:easeSet
    switch ($style) {
        1 { return @{ y = @{ t = 0, 0.45, 1; v = 0, (-$h), 0; e = $null, $z.cubicOut, $z.cubicIn }
                      sx = @{ t = 0, 0.45, 1; v = 1, $s, 1; e = $null, $z.sine, $z.sine }
                      sy = @{ t = 0, 0.45, 1; v = 1, $s, 1; e = $null, $z.sine, $z.sine } } }
        2 { return @{ y = @{ t = 0, 0.4, 0.68, 0.84, 1; v = 0, (-$h), 0, (-$h * 0.3), 0; e = $null, $z.cubicOut, $z.cubicIn, $z.cubicOut, $z.cubicIn }
                      sx = @{ t = 0, 0.4, 0.68, 0.84, 1; v = 1, 0.9, 1.25, 0.98, 1; e = $null, $z.sine, $z.sine, $z.sine, $z.sine }
                      sy = @{ t = 0, 0.4, 0.68, 0.84, 1; v = 1, 1.2, 0.72, 1.05, 1; e = $null, $z.sine, $z.sine, $z.sine, $z.sine } } }
        3 { return @{ y = @{ t = 0, 0.45, 1; v = 0, (-$h), 0; e = $null, $z.cubicOut, $z.cubicIn }
                      r = @{ t = 0, 0.85, 1; v = 0, 360, 360; e = $null, $z.sine, $null }
                      sx = @{ t = 0, 0.45, 1; v = 1, $s, 1; e = $null, $z.sine, $z.sine }
                      sy = @{ t = 0, 0.45, 1; v = 1, $s, 1; e = $null, $z.sine, $z.sine } } }
        4 { return @{ y = @{ t = 0, 0.35, 1; v = 0, (-$h * 0.3), 0; e = $null, $z.cubicOut, $z.cubicIn }
                      sx = @{ t = 0, 0.35, 0.7, 1; v = 1, ($s * 1.25), 0.95, 1; e = $null, $z.cubicOut, $z.sine, $z.sine }
                      sy = @{ t = 0, 0.35, 0.7, 1; v = 1, ($s * 1.25), 0.95, 1; e = $null, $z.cubicOut, $z.sine, $z.sine } } }
        5 { return @{ y = @{ t = 0, 0.4, 1; v = 0, (-$h * 0.5), 0; e = $null, $z.cubicOut, $z.cubicIn }
                      r = @{ t = 0, 0.2, 0.45, 0.65, 0.85, 1; v = 0, -18, 16, -10, 6, 0; e = $null, $z.sine, $z.sine, $z.sine, $z.sine, $z.sine } } }
        6 { return @{ y = @{ t = 0, 0.3, 1; v = 0, (-$h), 0; e = $null, $z.cubicOut, $z.elastic }
                      sx = @{ t = 0, 0.3, 1; v = 1, $s, 1; e = $null, $z.cubicOut, $z.elastic }
                      sy = @{ t = 0, 0.3, 1; v = 1, $s, 1; e = $null, $z.cubicOut, $z.elastic } } }
        7 { return @{ y = @{ t = 0, 1; v = (-$h), 0; e = $null, $z.bounce }
                      sx = @{ t = 0, 1; v = $s, 1; e = $null, $z.cubicOut }
                      sy = @{ t = 0, 1; v = $s, 1; e = $null, $z.cubicOut } } }
        8 { return @{ y = @{ t = 0, 0.5, 1; v = 0, (-$h), 0; e = $null, $z.sine, $z.sine }
                      r = @{ t = 0, 0.5, 1; v = 0, -6, 0; e = $null, $z.sine, $z.sine }
                      sx = @{ t = 0, 0.5, 1; v = 1, $s, 1; e = $null, $z.sine, $z.sine }
                      sy = @{ t = 0, 0.5, 1; v = 1, $s, 1; e = $null, $z.sine, $z.sine } } }
        9 { return @{ y = @{ t = 0, 0.5, 1; v = 0, (-$h * 0.8), 0; e = $null, $z.cubicOut, $z.cubicIn }
                      sx = @{ t = 0, 0.25, 0.5, 0.75, 1; v = 1, 0.05, -1, 0.05, 1; e = $null, $z.sine, $z.sine, $z.sine, $z.sine } } }
        10 { return @{ y = @{ t = 0, 0.2, 0.5, 1; v = 0, (-$h * 0.6), 0, 0; e = $null, $z.cubicOut, $z.cubicIn, $z.sine }
                       sx = @{ t = 0, 0.2, 0.45, 0.7, 1; v = 1, 0.7, 1.35, 0.94, 1; e = $null, $z.cubicOut, $z.sine, $z.sine, $z.sine }
                       sy = @{ t = 0, 0.2, 0.45, 0.7, 1; v = 1, 1.6, 0.7, 1.12, 1; e = $null, $z.cubicOut, $z.sine, $z.sine, $z.sine } } }
    }
    return @{}
}
function Play-Jump($b, [int]$ms) {
    $h = [double]$cfg.jumpHeight / 100 * [double]$main.FontSize
    $s = [double]$cfg.jumpScale / 100
    $propX = [System.Windows.Media.ScaleTransform]::ScaleXProperty
    $propY = [System.Windows.Media.ScaleTransform]::ScaleYProperty
    $propR = [System.Windows.Media.RotateTransform]::AngleProperty
    $propT = [System.Windows.Media.TranslateTransform]::YProperty
    $b.scale.BeginAnimation($propX, $null); $b.scale.BeginAnimation($propY, $null)
    $b.rot.BeginAnimation($propR, $null); $b.move.BeginAnimation($propT, $null)
    $b.scale.ScaleX = 1; $b.scale.ScaleY = 1; $b.rot.Angle = 0; $b.move.X = 0; $b.move.Y = 0
    $spec = Get-JumpSpec ([int]$cfg.hiJump) $h $s
    foreach ($item in @(@('sx', $b.scale, $propX), @('sy', $b.scale, $propY), @('r', $b.rot, $propR), @('y', $b.move, $propT))) {
        $part = $spec[$item[0]]
        if ($null -eq $part) { continue }
        $item[1].BeginAnimation($item[2], (New-Keys $part.t $part.v $part.e $ms))
    }
}
# the letter that was current is no longer sung: its copy lives for the rest of its hop
function Release-Jump {
    $now = $script:uptime.ElapsedMilliseconds
    $ms = [Math]::Max(120, [int]$cfg.jumpTime)
    foreach ($old in $jumpBlocks) { if ($old.alive -and $old.expire -eq 0) { $old.expire = [long][Math]::Max($now + 30, $old.born + $ms) } }
}
function Start-Jump([int]$index) {
    $text = [string]$script:target
    if ($index -lt 0 -or $index -ge $text.Length -or $text.Length -ne $script:display.Length) { return }
    $rect = Get-GlyphRect $index
    if ($null -eq $rect) { return }
    $now = $script:uptime.ElapsedMilliseconds
    $ms = [Math]::Max(120, [int]$cfg.jumpTime)
    Release-Jump
    $b = $jumpBlocks[$script:jumpNext]
    $script:jumpNext = ($script:jumpNext + 1) % $jumpBlocks.Count
    $tb = $b.tb
    foreach ($property in 'FontFamily', 'FontSize', 'FontStyle', 'FontWeight', 'LineHeight', 'LineStackingStrategy') { $tb.$property = $main.$property }
    $tb.Text = [string]$text[$index]
    $tb.Width = [double]$rect[2]
    $tb.Foreground = if ($script:jumpRainbow) { $script:jumpRainbow } else { $script:jumpBrush }
    $tb.Effect = $script:jumpFx
    [System.Windows.Controls.Canvas]::SetLeft($tb, [double]$rect[0])
    [System.Windows.Controls.Canvas]::SetTop($tb, [double]$rect[1])
    $tb.Visibility = 'Visible'
    $b.index = $index; $b.born = [long]$now; $b.expire = [long]0; $b.alive = $true
    $script:jumpLive = $true
    Play-Jump $b $ms
}
# hides finished copies; true when the range of letters that must stay hidden in the line has changed
function Update-JumpHold {
    $now = $script:uptime.ElapsedMilliseconds
    $min = -1; $live = $false
    foreach ($b in $jumpBlocks) {
        if (-not $b.alive) { continue }
        $live = $true
        if ($b.expire -gt 0) {
            if ($now -ge $b.expire) { $b.alive = $false; $b.tb.Visibility = 'Collapsed' }
            elseif ($min -lt 0 -or $b.index -lt $min) { $min = $b.index }
        }
    }
    $script:jumpLive = $live
    if ($min -ne $script:jumpHold) { $script:jumpHold = $min; return $true }
    return $false
}
function Update-Outline {
    $size = [double]$cfg.outlineSize
    $brush = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $cfg.outlineColor)
    foreach ($edge in $edges) {
        $block = $edge.block
        if (-not $cfg.outline) { $block.Visibility = 'Collapsed'; continue }
        $block.Visibility = 'Visible'
        foreach ($property in 'FontFamily', 'FontSize', 'FontStyle', 'FontWeight', 'Width', 'LineHeight', 'LineStackingStrategy', 'LayoutTransform') {
            $block.$property = $main.$property
        }
        $block.Foreground = $brush
        $edge.shift.X = [Math]::Cos($edge.angle) * $size
        $edge.shift.Y = [Math]::Sin($edge.angle) * $size
    }
}
function Sync-Layers {
    if ([int]$cfg.text3d -eq 0 -and -not $cfg.outline) { return }
    $t = $script:display
    $a = [Math]::Max(0, [Math]::Min($t.Length, $script:from))
    $b = [Math]::Max($a, [Math]::Min($t.Length, $script:to))
    $parts = $t.Substring(0, $a), $t.Substring($a, $b - $a), $t.Substring($b)
    foreach ($layer in $script:allLayers) {
        if ($layer.block.Visibility -ne 'Visible') { continue }
        for ($i = 0; $i -lt 3; $i++) { if ($layer.runs[$i].Text -cne $parts[$i]) { $layer.runs[$i].Text = $parts[$i] } }
    }
}
function Get-Shade($color, [double]$factor, [double]$alpha) {
    [System.Windows.Media.Color]::FromArgb([byte](255 * $alpha), [byte]($color.R * $factor), [byte]($color.G * $factor), [byte]($color.B * $factor))
}
function Update-3D {
    $type = [int]$cfg.text3d
    $depth = [Math]::Max(2, [Math]::Min(14, [int]$cfg.depth))
    $angle = [double]$cfg.angle3d * [Math]::PI / 180
    $base = if ($cfg.depthColor) { ConvertTo-Color $cfg.depthColor } else { $fillBrush.Color }
    $glow = [Math]::Max([double]0, [Math]::Min([double]1, [double]$cfg.glowPower / 100))
    $main.Effect.Opacity = if ($type -or $cfg.outline) { 0.25 * $glow } else { $glow }
    $main.Effect.BlurRadius = [double]$cfg.glowSize
    $main.Effect.Color = ConvertTo-Color $cfg.shadowColor
    Update-Outline
    foreach ($layer in $layers) {
        $i = $layer.level
        $block = $layer.block
        $layer.wob.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
        $layer.shift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
        $layer.shift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
        if ($type -eq 0 -or $i -gt $depth) { $block.Visibility = 'Collapsed'; continue }
        $block.Visibility = 'Visible'
        foreach ($property in 'FontFamily', 'FontSize', 'FontStyle', 'FontWeight', 'Width', 'LineHeight', 'LineStackingStrategy', 'LayoutTransform') {
            $block.$property = $main.$property
        }
        $fade = 1 - $i / ($depth + 1)
        $step = 1.6; $scale = 1.0; $rise = 0.0
        $color = Get-Shade $base (0.25 + 0.45 * $fade) 1
        switch ($type) {
            2 { $step = 0.6; $scale = 1 - 0.022 * $i; $rise = -3.2 * $i; $color = Get-Shade $base (0.15 + 0.6 * $fade) 1 }
            3 { $step = 3.2; $color = Get-Shade $base 0 (0.75 * $fade) }
            4 { $step = 2.4; $color = Get-Shade $fxBrush.Color 1 (0.6 * $fade) }
            5 { $step = 3.5; $retro = '#FFFF2D95', '#FF00E5FF', '#FFFFE600'; $color = ConvertTo-Color ($retro[$i % 3]) }
            6 { $step = 1.4; $gold = if ($cfg.depthColor) { $base } else { ConvertTo-Color '#FFFFC247' }; $color = Get-Shade $gold (0.3 + 0.55 * $fade) 1 }
            7 { $step = 0.0; $scale = 1 + 0.07 * $i; $color = Get-Shade $base 1 (0.35 * $fade) }
        }
        $block.Foreground = New-Object System.Windows.Media.SolidColorBrush($color)
        $layer.runs[0].Foreground = [System.Windows.Media.Brushes]::Transparent
        $layer.runs[2].Foreground = [System.Windows.Media.Brushes]::Transparent
        $layer.scale.ScaleX = $scale
        $layer.scale.ScaleY = $scale
        $layer.shift.X = [Math]::Cos($angle) * $step * $i
        $layer.shift.Y = [Math]::Sin($angle) * $step * $i + $rise
        if ($cfg.wobble) { Start-PingPong $layer.wob ([System.Windows.Media.TranslateTransform]::XProperty) (-1.8 * $i) (1.8 * $i) 1.8 }
    }
    Sync-Layers
}
# entry animations with "d" let the depth spring out from far away
function Start-Depth($spec, [int]$ms, $ease) {
    if ([int]$cfg.text3d -eq 0 -or -not $spec.ContainsKey('d')) { return }
    foreach ($layer in $layers) {
        $x = $layer.shift.X; $y = $layer.shift.Y
        $a = New-Anim ($x * $spec['d']) $x $ms $ease
        $b = New-Anim ($y * $spec['d'] - 4 * $layer.level) $y $ms $ease
        $a.FillBehavior = 'Stop'; $b.FillBehavior = 'Stop'
        $layer.shift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $a)
        $layer.shift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $b)
    }
}

# ---------- Previous lines drifting into the distance ----------
$trail = $window.FindName('Trail')
$script:history = @('', '', '')
$ghosts = @(for ($i = 0; $i -lt 3; $i++) {
    $block = New-Object System.Windows.Controls.TextBlock
    $block.TextWrapping = 'Wrap'; $block.TextAlignment = 'Center'
    $block.HorizontalAlignment = 'Center'; $block.VerticalAlignment = 'Center'
    $block.Opacity = 0
    $block.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    $scale = New-Object System.Windows.Media.ScaleTransform
    $shift = New-Object System.Windows.Media.TranslateTransform
    $chain = New-Object System.Windows.Media.TransformGroup
    $chain.Children.Add($scale); $chain.Children.Add($shift)
    $block.RenderTransform = $chain
    [void]$trail.Children.Add($block)
    [pscustomobject]@{ block = $block; scale = $scale; shift = $shift }
})
function Push-Trail([string]$text) {
    if (-not $cfg.trail) { return }
    $script:history = @($text, $script:history[0], $script:history[1])
    $sizes = 1.0, 0.72, 0.52, 0.36
    $alphas = 0.9, 0.5, 0.28, 0.12
    $heights = 0.0, 1.7, 2.7, 3.45
    for ($i = 0; $i -lt 3; $i++) {
        $g = $ghosts[$i]
        $g.block.Text = $script:history[$i]
        $g.block.FontFamily = $main.FontFamily
        $g.block.FontSize = $main.FontSize
        $g.block.Foreground = $dimBrush
        $g.block.MaxWidth = [Math]::Max(60, $window.Width - 60)
        $g.scale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-Anim $sizes[$i] $sizes[$i + 1] 700))
        $g.scale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-Anim $sizes[$i] $sizes[$i + 1] 700))
        $g.shift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Anim (-$heights[$i] * $main.FontSize) (-$heights[$i + 1] * $main.FontSize) 700))
        $g.block.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim $alphas[$i] $alphas[$i + 1] 700))
    }
}

$script:display = ''
$script:from = 0
$script:to = 100000
$script:progress = 1.0
function Render-Text {
    $t = $script:display
    $n = $t.Length
    $a = [Math]::Max(0, [Math]::Min($n, $script:from))
    $b = [Math]::Max($a, [Math]::Min($n, $script:to))
    $f = [Math]::Max($a, [Math]::Min($b, [int][Math]::Round($script:progress * $n)))
    # highlight: the letter that is being sung (and, in word modes, its whole word) sits between the sung and the unsung part
    $ws = $f; $we = $f; $li = $f; $has = $false
    $spec = $script:hiSpec
    if ($null -ne $spec -and $f -lt $b) {
        while ($li -lt $b -and [char]::IsWhiteSpace($t[$li])) { $li++ }
        if ($li -lt $b) {
            $has = $true
            $ws = $li; $we = $li + 1
            if ($spec.wordMode) {
                while ($ws -gt $a -and -not [char]::IsWhiteSpace($t[$ws - 1])) { $ws-- }
                while ($we -lt $b -and -not [char]::IsWhiteSpace($t[$we])) { $we++ }
            }
        } else { $li = $f }
    }
    # letters whose hopping copy is still in the air stay hidden for a moment (the copy lands on the same spot)
    $hs = $ws
    if ($script:jumpHold -ge 0) { $hs = [Math]::Max($a, [Math]::Min($ws, $script:jumpHold)) }
    $parts = $t.Substring(0, $a), $t.Substring($a, $hs - $a), $t.Substring($we, $b - $we), $t.Substring($b)
    $holdText = $t.Substring($hs, $ws - $hs)
    if ($holdRun.Text -cne $holdText) { $holdRun.Text = $holdText }
    # while typing, the next hidden letter moves into its own underlined run (the layout does not change)
    $caretText = ''
    if ($script:caret -and $b -lt $n) { $caretText = $t.Substring($b, 1); $parts[3] = $t.Substring($b + 1) }
    for ($i = 0; $i -lt 4; $i++) { if ($runs[$i].Text -cne $parts[$i]) { $runs[$i].Text = $parts[$i] } }
    if ($caretRun.Text -cne $caretText) { $caretRun.Text = $caretText }
    if ($has -or $script:hiShown) {
        if ($has) {
            $hiParts = $t.Substring($ws, $li - $ws), $t.Substring($li, 1), $t.Substring($li + 1, $we - $li - 1)
            if ($spec.rbRuns.Count -gt 0) {
                # rainbow: every new letter (or word) gets its own colour
                $hue = (47 * $(if ($spec.wordMode) { $ws } else { $li })) % 360
                if ($hue -ne $script:hiHue) {
                    $script:hiHue = $hue
                    $rgb = [Native]::HsvToRgb($hue, 0.55, 1.0)
                    $rainbow = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb($rgb[0], $rgb[1], $rgb[2]))
                    foreach ($k in $spec.rbRuns) { $hiRuns[$k].Foreground = $rainbow }
                    if ($script:jumpOn) { $hiRuns[1].Foreground = [System.Windows.Media.Brushes]::Transparent }
                    $script:jumpRainbow = if ($spec.letterRainbow) { $rainbow } else { $null }
                }
            }
        } else { $hiParts = '', '', '' }
        for ($i = 0; $i -lt 3; $i++) { if ($hiRuns[$i].Text -cne $hiParts[$i]) { $hiRuns[$i].Text = $hiParts[$i] } }
        $script:hiShown = $has
    }
    # a new letter is being sung: a copy of it hops; when the line is done the last copy is released
    if ($script:jumpOn -and -not $script:isCollage -and -not ($script:mode -eq 'code' -and $script:step -gt 0)) {
        $current = if ($has) { $li } else { -1 }
        if ($current -ne $script:lastLi) {
            $script:lastLi = $current
            if ($current -ge 0) { Start-Jump $current } else { Release-Jump }
        }
    }
    Sync-Layers
}
$script:lastFill = -1
function Set-Text([string]$text, [int]$from = 0, [int]$to = 100000) {
    $script:display = $text; $script:from = $from; $script:to = $to
    $script:lastFill = -1
    Render-Text
}

# Keep a window reachable even if the monitor layout changed
function Limit-Position($win, [double]$x, [double]$y) {
    $left = [System.Windows.SystemParameters]::VirtualScreenLeft
    $top = [System.Windows.SystemParameters]::VirtualScreenTop
    $right = $left + [System.Windows.SystemParameters]::VirtualScreenWidth
    $bottom = $top + [System.Windows.SystemParameters]::VirtualScreenHeight
    $win.Left = [Math]::Max($left, [Math]::Min($x, $right - $win.Width))
    $win.Top = [Math]::Max($top, [Math]::Min($y, $bottom - $win.Height))
}
function Apply-Layout {
    $sx = [double]$cfg.textX / 100; $sy = [double]$cfg.textY / 100
    $main.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($sx, $sy)
    $picReserve = if ($cfg.pic -and [int]$cfg.picLayout -le 1) { 2 * ([double]$cfg.picSize + 16) } else { 0 }
    $main.Width = [Math]::Max(40, ($window.Width - 50 - $picReserve) / $sx)
    $main.LineStackingStrategy = 'BlockLineHeight'
    # lebar tetap supaya teks tetap terbungkus di dalam Viewbox (10 + 10 = margin panel)
    $glassPanel.Width = [Math]::Max(100, $window.Width - 20)
    $main.LineHeight = [double]$cfg.size * 1.3 * [double]$cfg.line / 100
    $window.FindName('Float').MaxHeight = [Math]::Max(60, $window.Height - 100)
    Apply-View
    Update-3D
    Sync-Probe
    try { Apply-Pic; Update-PicOffset } catch { Write-Log "gambar layout: $_" }
}
function Apply-Position {
    Stop-Move
    $window.Width = [Math]::Max(120, $screenW * [double]$cfg.width / 100)
    $window.Height = [Math]::Max(200, $screenH * [double]$cfg.height / 100)
    Apply-Layout
    if ($null -ne $cfg.lyricX) { Limit-Position $window $cfg.lyricX $cfg.lyricY }
    else {
        $y = switch ([int]$cfg.preset % 3) {
            0 { $screenH - $window.Height - 40 }
            1 { ($screenH - $window.Height) / 2 }
            2 { 20 }
        }
        Limit-Position $window (($screenW - $window.Width) / 2) $y
    }
    if ($null -ne $cfg.cardX) { Limit-Position $card $cfg.cardX $cfg.cardY }
    else { Limit-Position $card 24 24 }
    Update-Effects
    Update-AutoTilt
}
# installed Windows fonts plus anything dropped in the "fonts" folder
$fontMap = [ordered]@{}
$installed = @{}
foreach ($family in [System.Windows.Media.Fonts]::SystemFontFamilies) { $installed[$family.Source] = $family }
foreach ($name in 'Segoe UI', 'Segoe UI Light', 'Segoe UI Black', 'Segoe Script', 'Segoe Print', 'Arial', 'Arial Black', 'Arial Rounded MT Bold',
    'Bahnschrift', 'Calibri', 'Cambria', 'Candara', 'Century Gothic', 'Comic Sans MS', 'Consolas', 'Constantia', 'Corbel', 'Courier New',
    'Franklin Gothic Medium', 'Gabriola', 'Garamond', 'Georgia', 'Impact', 'Ink Free', 'Lucida Console', 'Lucida Handwriting', 'MV Boli',
    'Palatino Linotype', 'Sylfaen', 'Tahoma', 'Times New Roman', 'Trebuchet MS', 'Verdana', 'Leelawadee UI', 'Yu Gothic UI', 'Malgun Gothic',
    'Brush Script MT', 'Algerian', 'Broadway', 'Stencil', 'Jokerman', 'Old English Text MT', 'Papyrus', 'Curlz MT') {
    # light and black variants are weights of a family, so test the family too
    if ($installed.ContainsKey($name) -or $installed.ContainsKey(($name -replace ' (Light|Black)$', ''))) {
        $fontMap[$name] = New-Object System.Windows.Media.FontFamily($name)
    }
}
$installed = $null
$fontDir = Join-Path $root 'fonts'
if (Test-Path -LiteralPath $fontDir) {
    try {
        foreach ($family in [System.Windows.Media.Fonts]::GetFontFamilies($fontDir + '\')) {
            $fontMap[($family.Source -replace '^.*#', '')] = $family
        }
    } catch { Write-Log "fonts: $_" }
}
# copy the chosen files into the "fonts" folder and make them usable at once
function Add-FontFiles {
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title = 'Tambah font'
    $dialog.Filter = 'Font (*.ttf;*.otf)|*.ttf;*.otf'
    $dialog.Multiselect = $true
    if (-not $dialog.ShowDialog($script:settingsWin)) { return }
    if (-not (Test-Path -LiteralPath $fontDir)) { [void](New-Item -ItemType Directory -Path $fontDir) }
    $added = @(); $failed = @(); $later = @(); $select = $null
    foreach ($file in $dialog.FileNames) {
        $label = [System.IO.Path]::GetFileName($file)
        try {
            $ext = [System.IO.Path]::GetExtension($file).ToLower()
            if ($ext -ne '.ttf' -and $ext -ne '.otf') { $failed += $label; continue }
            # "#" and "%" break font addresses; a different file with the same name gets a number
            $base = [System.IO.Path]::GetFileNameWithoutExtension($file) -replace '[#%]', ''
            if (-not $base) { $base = 'font' }
            $hash = (Get-FileHash -LiteralPath $file).Hash
            $dest = Join-Path $fontDir "$base$ext"; $n = 2; $copied = $false
            while ((Test-Path -LiteralPath $dest) -and (Get-FileHash -LiteralPath $dest).Hash -ne $hash) { $dest = Join-Path $fontDir "$base-$n$ext"; $n++ }
            if (-not (Test-Path -LiteralPath $dest)) { Copy-Item -LiteralPath $file -Destination $dest; Unblock-File -LiteralPath $dest; $copied = $true }
            $families = @([System.Windows.Media.Fonts]::GetFontFamilies($dest))
            if ($families.Count -eq 0) {
                if ($copied) { Remove-Item -LiteralPath $dest }
                $failed += $label; continue
            }
            foreach ($family in $families) {
                $name = $family.Source -replace '^.*#', ''
                $select = $name
                if ($fontMap.Contains($name)) { if ($copied) { $later += $name }; continue }
                $fontMap[$name] = $family
                $item = New-Object System.Windows.Controls.ListBoxItem
                $item.Content = $name; $item.Tag = $name; $item.FontFamily = $family
                [void]$script:ui.Font.Items.Add($item)
                $added += $name
            }
        } catch { $failed += $label; Write-Log "tambah font $file : $_" }
    }
    $script:ui.FontSearch.Text = ''
    foreach ($item in $script:ui.Font.Items) {
        if ($item.Tag -eq $select) { $script:ui.Font.SelectedItem = $item; $script:ui.Font.ScrollIntoView($item) }
    }
    $text = @()
    if ($added.Count) { $text += "Ditambahkan: $($added -join ', ')." }
    if ($later.Count) { $text += "Nama font sudah ada: $(($later | Select-Object -Unique) -join ', '). Varian barunya aktif setelah aplikasi dibuka ulang." }
    if ($failed.Count) { $text += "Tidak bisa dibaca: $($failed -join ', ')." }
    if (-not $text.Count) { $text += 'Font itu sudah ada di daftar.' }
    $script:ui.FontStatus.Text = $text -join ' '
}
$spotNames = 'Kiri atas', 'Atas', 'Kanan atas', 'Kiri', 'TENGAH', 'Kanan', 'Kiri bawah', 'Bawah', 'Kanan bawah'
$weightNames = 'Ikuti tombol Huruf tebal', 'Tipis', 'Normal', 'Sedang', 'Tebal', 'Sangat tebal', 'Hitam'
$fontWeights = @($null, [System.Windows.FontWeights]::Light, [System.Windows.FontWeights]::Normal, [System.Windows.FontWeights]::Medium, [System.Windows.FontWeights]::Bold, [System.Windows.FontWeights]::ExtraBold, [System.Windows.FontWeights]::Black)
$caseNames = 'Seperti aslinya', 'HURUF BESAR SEMUA', 'huruf kecil semua', 'Kapital Tiap Kata'
$moveModes = 'Tetap di tempat', 'Acak', 'Berurutan', 'Tengah lalu pindah', 'Atas dan bawah', 'Kiri dan kanan'
$script:moveCount = 0
$script:spotStep = -1
$script:lastSpot = -1
# freeze the window where it is right now and cancel arrows and lean
function Stop-Move {
    $left = $window.Left; $top = $window.Top
    $window.BeginAnimation([System.Windows.Window]::LeftProperty, $null)
    $window.BeginAnimation([System.Windows.Window]::TopProperty, $null)
    $window.Left = $left; $window.Top = $top
    Stop-Arrows
    Stop-Lean
}
# glide to a new place: ease in and out at 60 fps, with soft arrows and an automatic perspective swing
function Move-Window([double]$x, [double]$y) {
    Stop-Move
    $fromX = $window.Left; $fromY = $window.Top
    $dx = $x - $fromX; $dy = $y - $fromY
    # the final position is set first; the animation only draws the way there
    $window.Left = $x; $window.Top = $y
    $ms = [int]$cfg.moveTime
    if ($ms -le 0 -or ([Math]::Abs($dx) + [Math]::Abs($dy)) -lt 2) { Update-AutoTilt; return }
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = 'EaseInOut'
    foreach ($item in @(@([System.Windows.Window]::LeftProperty, $fromX, $x), @([System.Windows.Window]::TopProperty, $fromY, $y))) {
        $a = New-Anim $item[1] $item[2] $ms $ease
        $a.FillBehavior = 'Stop'
        [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [int]$cfg.animFps)
        $window.BeginAnimation($item[0], $a)
    }
    Start-AutoTilt $x $y $dx $dy $ms
    Start-Arrows $fromX $fromY $x $y $ms
}
function Move-Spot {
    $mode = [int]$cfg.moveMode
    if ($mode -eq 0 -or $script:editing) { return }
    $script:moveCount++
    if ($script:moveCount -lt [int]$cfg.moveEvery) { return }
    $script:moveCount = 0
    $script:spotStep++
    $chosen = @($cfg.spots | ForEach-Object { [int]$_ })
    if ($chosen.Count -eq 0) { $chosen = @(4) }
    switch ($mode) {
        3 { $others = @($chosen | Where-Object { $_ -ne 4 }); if ($others.Count -eq 0) { $others = @(1, 7) }
            $spot = if ($script:spotStep % 2) { $others[$rand.Next($others.Count)] } else { 4 } }
        4 { $spot = (1, 7)[$script:spotStep % 2] }
        5 { $spot = (3, 5)[$script:spotStep % 2] }
        2 { $spot = $chosen[$script:spotStep % $chosen.Count] }
        default {
            $pool2 = @($chosen | Where-Object { $_ -ne $script:lastSpot })
            if ($pool2.Count -eq 0) { $pool2 = $chosen }
            $spot = $pool2[$rand.Next($pool2.Count)]
        }
    }
    $script:lastSpot = $spot
    $column = $spot % 3
    $row = [Math]::Floor($spot / 3)
    $x = [Math]::Max([double]0, [double]($screenW - $window.Width)) * $column / 2
    $y = [Math]::Max([double]0, [double]($screenH - $window.Height)) * $row / 2
    Move-Window $x $y
}
function Get-StyleColor { $styles[[int]$cfg.style % $styles.Count].color }
function Apply-Style {
    $s = $styles[[int]$cfg.style % $styles.Count]
    $main.FontFamily = if ($cfg.genreFont -and $script:themeFont -and $fontMap.Contains($script:themeFont)) { $fontMap[$script:themeFont] } elseif ($cfg.font -and $fontMap.Contains([string]$cfg.font)) { $fontMap[[string]$cfg.font] } elseif ($fontMap.Contains($s.font)) { $fontMap[$s.font] } else { New-Object System.Windows.Media.FontFamily($s.font) }
    $main.FontStyle = if ($cfg.italic -or (-not $cfg.font -and $s.italic)) { [System.Windows.FontStyles]::Italic } else { [System.Windows.FontStyles]::Normal }
    $main.FontWeight = if ([int]$cfg.weight -gt 0 -and [int]$cfg.weight -lt $fontWeights.Count) { $fontWeights[[int]$cfg.weight] } elseif ($cfg.bold) { [System.Windows.FontWeights]::Bold } else { [System.Windows.FontWeights]::Normal }
    $glassPanel.Background.Opacity = if ($cfg.glass) { 1 } else { 0 }
    $glassPanel.BorderBrush.Opacity = if ($cfg.glass) { 1 } else { 0 }
    $next.FontFamily = $main.FontFamily
    $main.FontSize = [double]$cfg.size
    $next.FontSize = [double]$cfg.size * 0.48
    $shade.Visibility = if ($cfg.shade) { 'Visible' } else { 'Collapsed' }
    $info.Visibility = if ($cfg.showInfo) { 'Visible' } else { 'Collapsed' }
    $next.Visibility = if ($cfg.showNext) { 'Visible' } else { 'Collapsed' }
    Apply-CardLayout
    $trail.Visibility = if ($cfg.trail) { 'Visible' } else { 'Collapsed' }
    if ($cfg.lyrics -or $script:editing) { $window.Show() } else { $window.Hide() }
    if ($cfg.card -or $script:editing) { $card.Show() } else { $card.Hide() }
    $shown = [bool]($cfg.lyrics -or $cfg.card -or $script:editing)
    if ($shown -and -not $script:wasShown) { Poke-Media }
    $script:wasShown = $shown
    Apply-Layout
    Apply-Colors
    Apply-Motion
    Apply-PicMotion
    Update-Effects
}

# ---------- Animation ----------
$move = New-Object System.Windows.Media.TranslateTransform
$zoom = New-Object System.Windows.Media.ScaleTransform
$rotate = New-Object System.Windows.Media.RotateTransform
$skew = New-Object System.Windows.Media.SkewTransform
$jitter = New-Object System.Windows.Media.TranslateTransform
$group = New-Object System.Windows.Media.TransformGroup
foreach ($t in $zoom, $skew, $rotate, $move, $jitter) { $group.Children.Add($t) }
$stage.RenderTransform = $group
$blur = New-Object System.Windows.Media.Effects.BlurEffect
$blur.RenderingBias = 'Performance'
$blur.Radius = 0
# (the blur is attached to the stage only while an entry animation blurs the line - see Show-Line)

# name + property = (from, to, seconds). rx / ry rotate in real 3D.
$motions = @(
    @{ name = 'Diam' },
    @{ name = 'Denyut'; sx = @(1, 1.06, 0.5); sy = @(1, 1.06, 0.5) },
    @{ name = 'Melayang'; y = @(-7, 7, 1.6) },
    @{ name = 'Ayun'; r = @(-1.8, 1.8, 1.4) },
    @{ name = 'Denyut + Ayun'; sx = @(1, 1.06, 0.5); sy = @(1, 1.06, 0.5); r = @(-1.8, 1.8, 1.4) },
    @{ name = 'Kiri kanan'; x = @(-18, 18, 1.8) },
    @{ name = 'Getar'; x = @(-2.5, 2.5, 0.05); y = @(-1.5, 1.5, 0.07) },
    @{ name = 'Lompat'; y = @(0, -16, 0.38) },
    @{ name = 'Jeli'; sx = @(0.96, 1.05, 0.42); sy = @(1.05, 0.95, 0.42) },
    @{ name = 'Ombak miring'; k = @(-9, 9, 1.1) },
    @{ name = 'Napas'; op = @(1, 0.55, 1.5); sx = @(0.99, 1.02, 1.5); sy = @(0.99, 1.02, 1.5) },
    @{ name = 'Angka delapan'; x = @(-20, 20, 1.6); y = @(-7, 7, 0.8) },
    @{ name = 'Lingkaran'; x = @(-10, 10, 1.2); y = @(-10, 10, 0.6) },
    @{ name = 'Zoom pelan'; sx = @(0.92, 1.1, 4); sy = @(0.92, 1.1, 4) },
    @{ name = 'Detak cepat'; sx = @(1, 1.12, 0.22); sy = @(1, 1.12, 0.22) },
    @{ name = 'Goyang lucu'; r = @(-6, 6, 0.3) },
    @{ name = 'Melar samping'; sx = @(0.9, 1.12, 0.9) },
    @{ name = 'Kedip lembut'; op = @(1, 0.35, 0.5) },
    @{ name = 'Perahu'; y = @(-6, 6, 1.3); r = @(-2.5, 2.5, 2.1) },
    @{ name = '3D geleng'; ry = @(-28, 28, 2.2) },
    @{ name = '3D angguk'; rx = @(-20, 20, 1.8) },
    @{ name = '3D melayang'; ry = @(-18, 18, 2.6); rx = @(-10, 10, 1.9); y = @(-5, 5, 1.6) },
    @{ name = '3D kibar'; ry = @(-35, 35, 0.9); k = @(-4, 4, 0.9) },
    @{ name = '3D balik'; ry = @(-70, 70, 3) },
    @{ name = 'Tarian'; x = @(-14, 14, 1.1); r = @(-4, 4, 0.55) },
    @{ name = 'Bounce tinggi'; y = @(0, -30, 0.55) },
    @{ name = 'Gemetar halus'; x = @(-1, 1, 0.04); r = @(-0.4, 0.4, 0.06) },
    @{ name = 'Sirene'; op = @(1, 0.4, 0.25); sx = @(1, 1.04, 0.25); sy = @(1, 1.04, 0.25) },
    @{ name = 'Tekan lepas'; sx = @(1, 0.94, 0.35); sy = @(1, 1.08, 0.35) },
    @{ name = 'Ayun jam'; r = @(-9, 9, 1.2) },
    @{ name = 'Ombak laut'; y = @(-9, 9, 1.4); k = @(-6, 6, 2.8); r = @(-1.5, 1.5, 1.9) },
    @{ name = 'Spiral kecil'; x = @(-12, 12, 0.9); y = @(-12, 12, 0.45); r = @(-3, 3, 1.8) },
    @{ name = 'Ngambang miring'; k = @(-5, 5, 1.7); y = @(-10, 10, 2.1) },
    @{ name = '3D putar pelan'; ry = @(-45, 45, 3.4) },
    @{ name = '3D bergulir'; rx = @(-30, 30, 2.4); ry = @(-12, 12, 3.1) },
    @{ name = '3D kupu-kupu'; ry = @(-60, 60, 0.7); sx = @(0.95, 1.05, 0.7) },
    @{ name = 'Cair kental'; sx = @(0.97, 1.04, 1.7); sy = @(1.04, 0.97, 1.3); k = @(-3, 3, 2.3); y = @(-4, 4, 2.9) },
    @{ name = 'Tetesan'; y = @(0, 6, 0.9); sx = @(1, 0.97, 0.9); sy = @(1, 1.06, 0.9) },
    @{ name = 'Ombak cair'; k = @(-8, 8, 1.5); sx = @(0.98, 1.03, 1.9); sy = @(1.03, 0.98, 1.3); y = @(-6, 6, 2.2) }
)

# ---------- continuous motion ----------
$floater = $window.FindName('Float')
$floater.VerticalAlignment = 'Center'
$pulse = New-Object System.Windows.Media.ScaleTransform
$sway = New-Object System.Windows.Media.RotateTransform
$drift = New-Object System.Windows.Media.TranslateTransform
$lean = New-Object System.Windows.Media.SkewTransform
$loopGroup = New-Object System.Windows.Media.TransformGroup
foreach ($t in $pulse, $lean, $sway, $drift) { $loopGroup.Children.Add($t) }
$floater.RenderTransform = $loopGroup
$script:motionNow = ''

# ---------- real perspective: the text is mapped on a plane inside a 3D viewport ----------
[xml]$viewXaml = @"
<Viewport3D xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            ClipToBounds="False" IsHitTestVisible="False" Visibility="Collapsed">
  <Viewport3D.Camera>
    <PerspectiveCamera Position="0,0,1000" LookDirection="0,0,-1" UpDirection="0,1,0" FieldOfView="70"/>
  </Viewport3D.Camera>
  <ModelVisual3D>
    <ModelVisual3D.Content><AmbientLight Color="White"/></ModelVisual3D.Content>
  </ModelVisual3D>
  <Viewport2DVisual3D>
    <Viewport2DVisual3D.Geometry>
      <MeshGeometry3D Positions="-1,1,0 -1,-1,0 1,-1,0 1,1,0" TextureCoordinates="0,0 0,1 1,1 1,0" TriangleIndices="0 1 2 0 2 3"/>
    </Viewport2DVisual3D.Geometry>
    <Viewport2DVisual3D.Material>
      <DiffuseMaterial Viewport2DVisual3D.IsVisualHostMaterial="True" Brush="White"/>
    </Viewport2DVisual3D.Material>
  </Viewport2DVisual3D>
</Viewport3D>
"@
$view3d = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $viewXaml))
$quad = $view3d.Children[1]
[void]$stage.Children.Add($view3d)
$holder = New-Object System.Windows.Controls.Grid
$quadScale = New-Object System.Windows.Media.Media3D.ScaleTransform3D
$quadGroup = New-Object System.Windows.Media.Media3D.Transform3DGroup
$quadGroup.Children.Add($quadScale)
# base X, Y, Z from the sliders, then two extra rotations for moving effects (3, 4),
# then automatic perspective: tilt by place X, Y (5, 6) and lean while gliding X, Y, Z (7, 8, 9)
$axes = @(foreach ($v in @(@(1, 0, 0), @(0, 1, 0), @(0, 0, 1), @(1, 0, 0), @(0, 1, 0), @(1, 0, 0), @(0, 1, 0), @(1, 0, 0), @(0, 1, 0), @(0, 0, 1))) {
    $rotation = New-Object System.Windows.Media.Media3D.AxisAngleRotation3D
    $rotation.Axis = New-Object System.Windows.Media.Media3D.Vector3D($v[0], $v[1], $v[2])
    $quadGroup.Children.Add((New-Object System.Windows.Media.Media3D.RotateTransform3D($rotation)))
    $rotation
})
$quad.Transform = $quadGroup
$script:in3d = $false
$script:angleProp = [System.Windows.Media.Media3D.AxisAngleRotation3D]::AngleProperty

# ---------- automatic perspective (only while "Pindah lokasi" is switched on) ----------
function Test-AutoPersp { [bool]$cfg.autoPersp -and ([int]$cfg.moveMode -ne 0) -and -not $script:editing }
# the lyric turns its face towards the middle of the screen: left side -> turns right, top -> turns down
function Get-AutoTilt([double]$cx, [double]$cy) {
    $power = [double]$cfg.autoPerspPower / 100
    $nx = [Math]::Max([double]-1, [Math]::Min([double]1, ($cx - $screenW / 2) / ($screenW / 2)))
    $ny = [Math]::Max([double]-1, [Math]::Min([double]1, ($cy - $screenH / 2) / ($screenH / 2)))
    @((-$ny * 16 * $power), (-$nx * 30 * $power))
}
function Stop-Lean {
    foreach ($i in 7, 8, 9) { $axes[$i].BeginAnimation($script:angleProp, $null); $axes[$i].Angle = 0 }
}
function Clear-AutoTilt {
    foreach ($i in 5, 6) { $axes[$i].BeginAnimation($script:angleProp, $null); $axes[$i].Angle = 0 }
    Stop-Lean
}
# instant: tilt for wherever the window stands now
function Update-AutoTilt {
    if (-not (Test-AutoPersp)) { Clear-AutoTilt; return }
    $tilt = Get-AutoTilt ($window.Left + $window.Width / 2) ($window.Top + $window.Height / 2)
    foreach ($i in 0, 1) { $axes[5 + $i].BeginAnimation($script:angleProp, $null); $axes[5 + $i].Angle = [double]$tilt[$i] }
}
# a swing that leaves and returns: 0 -> peak -> 0
function Start-Lean($axis, [double]$peak, [int]$ms) {
    $axis.BeginAnimation($script:angleProp, $null)
    $axis.Angle = 0
    if ($ms -le 0 -or [Math]::Abs($peak) -lt 0.1) { return }
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $times = 0.0, 0.4, 1.0
    $values = 0.0, $peak, 0.0
    for ($i = 0; $i -lt 3; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms * $times[$i]))
        $frame = New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame($values[$i], $time)
        $frame.EasingFunction = New-Object System.Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
        [void]$a.KeyFrames.Add($frame)
    }
    $axis.BeginAnimation($script:angleProp, $a)
}
# while gliding: the tilt follows the new place and the text leans into the direction of travel
function Start-AutoTilt([double]$x, [double]$y, [double]$dx, [double]$dy, [int]$ms) {
    if (-not (Test-AutoPersp)) { return }
    $tilt = Get-AutoTilt ($x + $window.Width / 2) ($y + $window.Height / 2)
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = 'EaseInOut'
    foreach ($i in 0, 1) {
        $axis = $axes[5 + $i]
        $to = [double]$tilt[$i]
        $from = $axis.Angle
        $axis.BeginAnimation($script:angleProp, $null)
        $axis.Angle = $to
        $a = New-Anim $from $to $ms $ease
        $a.FillBehavior = 'Stop'
        $axis.BeginAnimation($script:angleProp, $a)
    }
    $power = [double]$cfg.autoPerspPower / 100
    $nx = [Math]::Max([double]-1, [Math]::Min([double]1, $dx / ($screenW * 0.5)))
    $ny = [Math]::Max([double]-1, [Math]::Min([double]1, $dy / ($screenH * 0.5)))
    Start-Lean $axes[7] ($ny * 14 * $power) $ms
    Start-Lean $axes[8] ($nx * 26 * $power) $ms
    Start-Lean $axes[9] ($nx * 4 * $power) $ms
}

function Get-Motion { $motions[[int]$cfg.motion % $motions.Count] }
function Apply-View {
    $motion = Get-Motion
    $need = [double]$cfg.rotX -or [double]$cfg.rotY -or [double]$cfg.rotZ -or $motion.ContainsKey('rx') -or $motion.ContainsKey('ry') -or (Test-AutoPersp)
    if ($need -and -not $script:in3d) {
        $stage.Children.Remove($floater)
        [void]$holder.Children.Add($floater)
        $quad.Visual = $holder
        $script:in3d = $true
    } elseif (-not $need -and $script:in3d) {
        $quad.Visual = $null
        $holder.Children.Clear()
        $stage.Children.Insert(0, $floater)
        $script:in3d = $false
    }
    $view3d.Visibility = if ($need) { 'Visible' } else { 'Collapsed' }
    if (-not $need) { return }
    $width = [Math]::Max([double]80, [double]($window.Width - 50))
    $wanted = [double]$cfg.size * 1.3 * [double]$cfg.line / 100 * [double]$cfg.textY / 100 * 4
    $height = [Math]::Max([double]80, [Math]::Min([double]($window.Height - 100), [double]$wanted))
    $holder.Width = $width; $holder.Height = $height
    $view3d.Width = $width; $view3d.Height = $height
    $quadScale.ScaleX = $width / 2
    $quadScale.ScaleY = $height / 2
    # camera distance that shows the unrotated plane at its normal size
    $fov = [double]$cfg.fov
    $view3d.Camera.FieldOfView = $fov
    $distance = ($width / 2) / [Math]::Tan($fov * [Math]::PI / 360)
    $view3d.Camera.Position = New-Object System.Windows.Media.Media3D.Point3D(0, 0, $distance)
    $view3d.Camera.FarPlaneDistance = $distance * 4
    $axes[0].Angle = [double]$cfg.rotX
    $axes[1].Angle = [double]$cfg.rotY
    $axes[2].Angle = [double]$cfg.rotZ
}

function Start-PingPong($target, $property, [double]$from, [double]$to, [double]$seconds) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($from, $to, (New-Object System.Windows.Duration([TimeSpan]::FromSeconds($seconds))))
    $a.AutoReverse = $true
    $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $a.EasingFunction = New-Object System.Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [int]$cfg.motionFps)
    $target.BeginAnimation($property, $a)
}
function Apply-Motion {
    $key = "$($cfg.motion)|$($cfg.motionPower)|$($cfg.motionSpeed)|$($cfg.motionFps)|$($script:fxSleep)"
    if ($key -eq $script:motionNow) { return }
    $script:motionNow = $key
    $motion = Get-Motion
    $angle = [System.Windows.Media.Media3D.AxisAngleRotation3D]::AngleProperty
    $map = @{
        sx = @($pulse, [System.Windows.Media.ScaleTransform]::ScaleXProperty, 1)
        sy = @($pulse, [System.Windows.Media.ScaleTransform]::ScaleYProperty, 1)
        r  = @($sway, [System.Windows.Media.RotateTransform]::AngleProperty, 0)
        x  = @($drift, [System.Windows.Media.TranslateTransform]::XProperty, 0)
        y  = @($drift, [System.Windows.Media.TranslateTransform]::YProperty, 0)
        k  = @($lean, [System.Windows.Media.SkewTransform]::AngleXProperty, 0)
        op = @($floater, [System.Windows.UIElement]::OpacityProperty, 1)
        rx = @($axes[3], $angle, 0)
        ry = @($axes[4], $angle, 0)
    }
    $power = [double]$cfg.motionPower / 100
    $speed = [double]$cfg.motionSpeed / 100
    foreach ($name in $map.Keys) {
        $target, $property, $rest = $map[$name]
        $target.BeginAnimation($property, $null)
        if ($motion.ContainsKey($name) -and -not $script:fxSleep) {
            $from, $to, $seconds = $motion[$name]
            $from = $rest + ($from - $rest) * $power
            $to = $rest + ($to - $rest) * $power
            if ($name -eq 'op') { $from = [Math]::Max([double]0.05, [double]$from); $to = [Math]::Max([double]0.05, [double]$to) }
            Start-PingPong $target $property $from $to ($seconds / $speed)
        }
    }
}
function ConvertTo-Color([string]$hex) { [System.Windows.Media.ColorConverter]::ConvertFromString($hex) }

# ---------- gradient lyric fill ----------
function Apply-Gradient {
    if (-not $cfg.gradient -or $cfg.rainbow) { $runs[1].Foreground = $fillBrush; return }
    $angle = [double]$cfg.gradAngle * [Math]::PI / 180
    $dx = [Math]::Cos($angle) / 2; $dy = [Math]::Sin($angle) / 2
    $gradient = New-Object System.Windows.Media.LinearGradientBrush
    $gradient.StartPoint = New-Object System.Windows.Point((0.5 - $dx), (0.5 - $dy))
    $gradient.EndPoint = New-Object System.Windows.Point((0.5 + $dx), (0.5 + $dy))
    $offset = 0.0
    foreach ($color in $fillBrush.Color, (ConvertTo-Color $cfg.grad2), (ConvertTo-Color $cfg.grad3)) {
        $gradient.GradientStops.Add((New-Object System.Windows.Media.GradientStop($color, $offset)))
        $offset += 0.5
    }
    if ($cfg.gradMove -and -not $script:fxSleep) {
        $gradient.SpreadMethod = 'Reflect'
        $slide = New-Object System.Windows.Media.TranslateTransform
        $gradient.RelativeTransform = $slide
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation(0, ($dx * 4), (New-Object System.Windows.Duration([TimeSpan]::FromSeconds(3))))
        $b = New-Object System.Windows.Media.Animation.DoubleAnimation(0, ($dy * 4), (New-Object System.Windows.Duration([TimeSpan]::FromSeconds(3))))
        foreach ($animation in $a, $b) {
            $animation.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($animation, [int]$cfg.motionFps)
        }
        $slide.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $a)
        $slide.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $b)
    }
    $runs[1].Foreground = $gradient
}

# ---------- colours of the music card and the settings window ----------
function Get-Alpha([string]$hex, [double]$percent) {
    $c = ConvertTo-Color $hex
    [System.Windows.Media.Color]::FromArgb([byte](255 * $percent / 100), $c.R, $c.G, $c.B)
}
function Get-CardInk($c) { if ((0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B) / 255 -gt 0.6) { '#FF101216' } else { '#FFFFFFFF' } }
function Set-ColorAlpha($c, [double]$percent) { [System.Windows.Media.Color]::FromArgb([byte][Math]::Round(255 * $percent / 100), $c.R, $c.G, $c.B) }
function Apply-Theme {
    $alpha = [double]$cfg.cardAlpha
    $look = [int]$cfg.cardLook
    $accent = if ($cfg.cardAccent) { ConvertTo-Color $cfg.cardAccent } else { $fillBrush.Color }
    $text = [string]$cfg.cardText
    $border = '#26FFFFFF'; $thick = 1.0
    $black = [System.Windows.Media.Colors]::Black
    $ca = Get-Alpha $cfg.cardTop $alpha
    $cb = Get-Alpha $cfg.cardBottom $alpha
    $cc = Get-Alpha $cfg.cardTop ($alpha * 0.9)
    switch ($look) {
        1 {   # solid
            $m = Get-UiMix (ConvertTo-Color $cfg.cardTop) (ConvertTo-Color $cfg.cardBottom) 0.6
            $ca = Set-ColorAlpha $m $alpha; $cb = $ca; $cc = $ca
        }
        2 {   # accent (the song colour when the lyric colour follows the song)
            $ca = Set-ColorAlpha $accent $alpha
            $cb = Set-ColorAlpha (Get-UiMix $accent $black 0.55) $alpha
            $cc = Set-ColorAlpha (Get-UiMix $accent $black 0.25) ($alpha * 0.9)
            $text = Get-CardInk $accent
        }
        3 {   # outline only
            $ca = Get-Alpha $cfg.cardBottom ($alpha * 0.3); $cb = $ca; $cc = $ca
            $border = '#FF{0:X2}{1:X2}{2:X2}' -f $accent.R, $accent.G, $accent.B; $thick = 2.0
        }
    }
    $cardUi.CardA.Color = $ca
    $cardUi.CardB.Color = $cb
    $cardUi.CardC.Color = $cc
    $cardUi.Card.BorderBrush = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $border)
    $cardUi.Card.BorderThickness = New-Object System.Windows.Thickness($thick)
    $cardUi.Title.Foreground = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $text)
    $cardUi.Artist.Foreground = New-Object System.Windows.Media.SolidColorBrush(Get-Alpha $text 65)
    $cardUi.Time.Foreground = New-Object System.Windows.Media.SolidColorBrush(Get-Alpha $text 55)
    foreach ($button in 'Prev', 'Play', 'NextSong', 'Gear') { $cardUi[$button].Foreground = $cardUi.Title.Foreground }
    $barColor = if ($look -eq 2) { ConvertTo-Color $text } else { $accent }
    $cardUi.Bar.Background = New-Object System.Windows.Media.SolidColorBrush($barColor)
    # the app windows (settings, PNGTuber, player panel, tray menu) follow the chosen theme - see Theme.ps1
    if ($script:themed -and $script:themed.Count -gt 0) { try { Update-UiThemes } catch { Write-Log "tema: $_" } }
}

# ---------- music card: shape (layout), cover shape, corners ----------
# place: below = buttons under the text, side = buttons on the right, poster = everything stacked and centred
$script:cardLayouts = @(
    @{ name = 'Klasik';        w = 360; h = 124; pad = 12; art = 1.0;  bar = 226; time = $true;  artist = $true;  prev = $true;  next = $true;  gear = $true;  place = 'below';  round = 0 }
    @{ name = 'Kapsul';        w = 420; h = 88;  pad = 8;  art = 0.72; bar = 206; time = $false; artist = $true;  prev = $true;  next = $true;  gear = $false; place = 'side';   round = 44 }
    @{ name = 'Kompak';        w = 300; h = 76;  pad = 10; art = 0.58; bar = 150; time = $false; artist = $true;  prev = $false; next = $false; gear = $false; place = 'side';   round = 0 }
    @{ name = 'Poster (tegak)'; w = 204; h = 292; pad = 12; art = 1.5;  bar = 172; time = $true;  artist = $true;  prev = $true;  next = $true;  gear = $true;  place = 'poster'; round = 0 }
    @{ name = 'Strip tipis';   w = 384; h = 56;  pad = 8;  art = 0.42; bar = 200; time = $false; artist = $false; prev = $true;  next = $true;  gear = $false; place = 'side';   round = 0 }
)
$cardLists = @{ CardLayout = 'cardLayout'; CardArt = 'cardArt'; CardCorner = 'cardCorner'; CardLook = 'cardLook'; CardAnim = 'cardAnim' }
$cardChoices = @{
    CardLayout = @('Klasik', 'Kapsul', 'Kompak', 'Poster (tegak)', 'Strip tipis')
    CardArt    = @('Kotak bulat', 'Lingkaran', 'Kotak tajam')
    CardCorner = @('Bulat', 'Sedang', 'Tajam')
    CardLook   = @('Gradien', 'Solid', 'Aksen (warna lagu)', 'Garis tepi')
    CardAnim   = @('Mati', 'Kucing lari', 'Astronot bulan', 'Ikan berenang', 'Roket antariksa', 'Ganti tiap lagu')
}
$script:cardLayKey = ''
$script:cardBarW = 226.0
function Set-Cell($el, [int]$col, [int]$row, [int]$colSpan = 1, [int]$rowSpan = 1) {
    [System.Windows.Controls.Grid]::SetColumn($el, $col); [System.Windows.Controls.Grid]::SetRow($el, $row)
    [System.Windows.Controls.Grid]::SetColumnSpan($el, $colSpan); [System.Windows.Controls.Grid]::SetRowSpan($el, $rowSpan)
}
function Apply-CardLayout {
    $i = [Math]::Max(0, [Math]::Min($script:cardLayouts.Count - 1, [int]$cfg.cardLayout))
    $cor = [Math]::Max(0, [Math]::Min(2, [int]$cfg.cardCorner))
    $shape = [Math]::Max(0, [Math]::Min(2, [int]$cfg.cardArt))
    $key = "$i|$cor|$shape|$($cfg.cardArtist)|$($cfg.cardAnim)"
    if ($key -eq $script:cardLayKey) { return }
    $script:cardLayKey = $key
    $L = $script:cardLayouts[$i]
    $u = $cardUi
    $extra = 0
    if ($script:caStrip) {
        $script:caStrip.Visibility = if ([int]$cfg.cardAnim -gt 0) { 'Visible' } else { 'Collapsed' }
        if ([int]$cfg.cardAnim -gt 0) { $extra = 54 }
        # capsule corners are very round: keep the strip clear of them
        $side = if ($L.round -gt 0) { 16 } else { 0 }
        $script:caStrip.Margin = New-Object System.Windows.Thickness($side, 6, $side, 0)
    }
    $card.Width = $L.w; $card.Height = $L.h + $extra
    $radius = if ($L.round -gt 0) { $L.round } else { @(28, 16, 4)[$cor] }
    $u.Card.CornerRadius = New-Object System.Windows.CornerRadius([double]$radius)
    $u.Card.Padding = New-Object System.Windows.Thickness([double]$L.pad)
    $u.ArtHost.LayoutTransform = New-Object System.Windows.Media.ScaleTransform([double]$L.art, [double]$L.art)
    $u.Art.CornerRadius = New-Object System.Windows.CornerRadius([double]@(14, 43, 3)[$shape])
    $poster = $L.place -eq 'poster'
    if ($poster) {
        Set-Cell $u.ArtHost 0 0 3 1; $u.ArtHost.HorizontalAlignment = 'Center'; $u.ArtHost.Margin = '0,0,0,6'
        Set-Cell $u.Info 0 1 3 1; $u.Info.Margin = '0,4,0,0'
        Set-Cell $u.Btns 0 2 3 1; $u.Btns.HorizontalAlignment = 'Center'
    } elseif ($L.place -eq 'side') {
        Set-Cell $u.ArtHost 0 0 1 3; $u.ArtHost.HorizontalAlignment = 'Left'; $u.ArtHost.Margin = '0,0,6,0'
        Set-Cell $u.Info 1 0 1 3; $u.Info.Margin = '0'
        Set-Cell $u.Btns 2 0 1 3; $u.Btns.HorizontalAlignment = 'Right'
    } else {
        Set-Cell $u.ArtHost 0 0 1 2; $u.ArtHost.HorizontalAlignment = 'Left'; $u.ArtHost.Margin = '0,0,2,0'
        Set-Cell $u.Info 1 0 1 1; $u.Info.Margin = '0'
        Set-Cell $u.Btns 1 1 1 1; $u.Btns.HorizontalAlignment = 'Left'
    }
    $align = if ($poster) { 'Center' } else { 'Left' }
    $u.Title.TextAlignment = $align; $u.Artist.TextAlignment = $align
    $u.Time.HorizontalAlignment = $align
    $u.Track.HorizontalAlignment = $align
    $u.Track.Width = [double]$L.bar
    $script:cardBarW = [double]$L.bar; $script:cardBar = -1.0
    $u.Time.Visibility = if ($L.time) { 'Visible' } else { 'Collapsed' }
    $u.Artist.Visibility = if ($L.artist -and $cfg.cardArtist) { 'Visible' } else { 'Collapsed' }
    $u.Prev.Visibility = if ($L.prev) { 'Visible' } else { 'Collapsed' }
    $u.NextSong.Visibility = if ($L.next) { 'Visible' } else { 'Collapsed' }
    $u.Gear.Visibility = if ($L.gear) { 'Visible' } else { 'Collapsed' }
    $u.Gear.Margin = if ($poster) { '14,0,0,0' } else { '56,0,0,0' }
    if (-not [double]::IsNaN($card.Left) -and -not [double]::IsNaN($card.Top)) { Limit-Position $card $card.Left $card.Top }
}
. (Join-Path $root 'Theme.ps1')

# ---------- letter highlight: the letter (or word) that is being sung gets its own look ----------
# word = look of the whole active word, letter = look of the active letter (a word look alone is used for the letter too)
# looks: color, box, soft (light box), line (underline), colorline, rainbow
$hiModes = @(
    @{ name = 'Mati' },
    @{ name = 'Huruf: warna'; letter = 'color' },
    @{ name = 'Huruf: kotak'; letter = 'box' },
    @{ name = 'Huruf: garis bawah'; letter = 'line' },
    @{ name = 'Huruf: warna + garis bawah'; letter = 'colorline' },
    @{ name = 'Huruf: pelangi'; letter = 'rainbow' },
    @{ name = 'Kata: warna'; word = 'color' },
    @{ name = 'Kata: kotak'; word = 'box' },
    @{ name = 'Kata: garis bawah'; word = 'line' },
    @{ name = 'Kata: pelangi'; word = 'rainbow' },
    @{ name = 'Kata kotak lembut, huruf warna'; word = 'soft'; letter = 'color' },
    @{ name = 'Kata warna, huruf kotak'; word = 'color'; letter = 'box' },
    @{ name = 'Kata garis bawah, huruf warna'; word = 'line'; letter = 'color' },
    @{ name = 'Huruf: kotak lembut'; letter = 'soft' },
    @{ name = 'Kata: kotak lembut'; word = 'soft' },
    @{ name = 'Kata pelangi, huruf kotak'; word = 'rainbow'; letter = 'box' },
    @{ name = 'Kata kotak lembut, huruf pelangi'; word = 'soft'; letter = 'rainbow' },
    @{ name = 'Kata garis bawah, huruf kotak'; word = 'line'; letter = 'box' }
)
function New-HiLine {
    $decoration = New-Object System.Windows.TextDecoration
    $decoration.Location = 'Underline'
    $decoration.Pen = New-Object System.Windows.Media.Pen($script:hiBrush, 2)
    $decoration.PenThicknessUnit = 'FontRecommended'
    $lines = New-Object System.Windows.TextDecorationCollection
    [void]$lines.Add($decoration)
    , $lines
}
function Set-HiStyle($run, [string]$look, $fill) {
    $run.ClearValue([System.Windows.Documents.TextElement]::BackgroundProperty)
    $run.ClearValue([System.Windows.Documents.Inline]::TextDecorationsProperty)
    $run.Foreground = $fill
    switch ($look) {
        'color'     { $run.Foreground = $script:hiBrush }
        'box'       { $run.Background = $script:hiBox; $run.Foreground = $script:hiInk }
        'soft'      { $run.Background = $script:hiSoft }
        'line'      { $run.TextDecorations = New-HiLine }
        'colorline' { $run.Foreground = $script:hiBrush; $run.TextDecorations = New-HiLine }
    }
}
function Apply-Highlight {
    $mode = [int]$cfg.hiMode
    if ($mode -lt 0 -or $mode -ge $hiModes.Count) { $mode = 0 }
    $c = ConvertTo-Color $cfg.hiColor
    $script:hiBrush = New-Object System.Windows.Media.SolidColorBrush($c)
    $script:hiBox = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(235, $c.R, $c.G, $c.B))
    $script:hiSoft = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(95, $c.R, $c.G, $c.B))
    # dark letters on a light box, light letters on a dark box
    $light = 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B
    $script:hiInk = New-Object System.Windows.Media.SolidColorBrush($(if ($cfg.hiInkColor) { ConvertTo-Color $cfg.hiInkColor } elseif ($light -gt 150) { [System.Windows.Media.Colors]::Black } else { [System.Windows.Media.Colors]::White }))
    $word = ''; $letter = ''
    if ($mode -gt 0) { $word = [string]$hiModes[$mode].word; $letter = [string]$hiModes[$mode].letter }
    $wordMode = [bool]$word
    if (-not $letter) { $letter = $word }
    $runLooks = $word, $letter, $word
    $fill = $runs[1].Foreground
    $rainbowRuns = @()
    for ($i = 0; $i -lt 3; $i++) {
        Set-HiStyle $hiRuns[$i] $runLooks[$i] $fill
        if ($runLooks[$i] -eq 'rainbow') { $rainbowRuns += $i }
    }
    $script:hiSpec = if ($mode -gt 0) { @{ wordMode = $wordMode; rbRuns = $rainbowRuns; letterRainbow = ($letter -eq 'rainbow') } } else { $null }
    # hopping letter: the real letter stays invisible while its copy hops (the box or underline stays)
    Clear-Jump
    $script:jumpOn = ($mode -gt 0 -and [int]$cfg.hiJump -gt 0)
    $script:jumpRainbow = $null
    $script:jumpBrush = switch ($letter) {
        'box'   { $script:hiInk }
        'soft'  { $fill }
        'line'  { $fill }
        default { $script:hiBrush }
    }
    $script:jumpFx = $null
    if ($script:jumpOn -and $cfg.hiGlow) {
        $glowColor = if ($cfg.jumpGlowColor) { ConvertTo-Color $cfg.jumpGlowColor } else { $c }
        $fxGlow = New-Object System.Windows.Media.Effects.DropShadowEffect
        $fxGlow.RenderingBias = 'Performance'
        $fxGlow.Color = $glowColor; $fxGlow.ShadowDepth = 0; $fxGlow.BlurRadius = [double]$cfg.hiGlowSize; $fxGlow.Opacity = 0.9
        $fxGlow.Freeze()
        $script:jumpFx = $fxGlow
    }
    if ($script:jumpOn) { $hiRuns[1].Foreground = [System.Windows.Media.Brushes]::Transparent }
    $script:hiHue = -1
    $script:lastFill = -1
    try { Render-Text } catch { Write-Log "highlight draw: $_"; $script:hiSpec = $null }
}

function Apply-Colors {
    $property = [System.Windows.Media.SolidColorBrush]::ColorProperty
    $auto = [bool]$cfg.autoColor -and [bool]$script:songColor
    $main1 = if ($auto) { $script:songColor } elseif ($cfg.color) { $cfg.color } else { Get-StyleColor }
    $effect = if ($cfg.colorFx -and -not $auto) { $cfg.colorFx } else { $main1 }
    foreach ($b in $fillBrush, $dimBrush, $fxBrush) { $b.BeginAnimation($property, $null) }
    $fillBrush.Color = ConvertTo-Color $main1
    $dimBrush.Color = ConvertTo-Color $cfg.color2
    $fxBrush.Color = ConvertTo-Color $effect
    Apply-Gradient
    Apply-Highlight
    Apply-Theme
    $next.Foreground = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $cfg.nextColor)
    $info.Foreground = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $cfg.infoColor)
    $shade.Background.GradientStops[0].Color = ConvertTo-Color $cfg.shadeColor
    Update-3D
    if ($cfg.rainbow -and -not $script:fxSleep) {
        $a = New-Object System.Windows.Media.Animation.ColorAnimationUsingKeyFrames
        $i = 0
        foreach ($hex in '#FFFF5A5A', '#FFFFC04D', '#FFF6FF66', '#FF5CFF9D', '#FF4DD8FF', '#FFB07CFF', '#FFFF5A5A') {
            $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromSeconds($i))
            $frame = New-Object System.Windows.Media.Animation.LinearColorKeyFrame([System.Windows.Media.ColorConverter]::ConvertFromString($hex), $time)
            [void]$a.KeyFrames.Add($frame)
            $i++
        }
        $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [int]$cfg.motionFps)
        $fillBrush.BeginAnimation($property, $a)
        $fxBrush.BeginAnimation($property, $a)
    }
}

$script:easeOut = New-Object System.Windows.Media.Animation.CubicEase
$script:easeOut.EasingMode = 'EaseOut'
$script:easeOut.Freeze()
function New-Anim([double]$from, [double]$to, [int]$ms, $ease = $null) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($from, $to, (New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds($ms))))
    if ($null -eq $ease) { $ease = $script:easeOut }
    $a.EasingFunction = $ease
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [int]$cfg.animFps)
    $a
}

# ---------- Effects: code rain, floating shapes, burst ----------
$fx = $window.FindName('Fx'); $burst = $window.FindName('Burst')
$fxBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Colors]::Gold)
$rand = New-Object System.Random
$script:fxKey = ''
$script:fxSleep = $false
$script:quietSince = 0
$script:wasShown = $false
$shapeData = @(
    'M15,0 A15,15 0 1 1 14.99,0 Z',
    'M15,0 L30,28 L0,28 Z',
    'M2,2 L28,2 L28,28 L2,28 Z',
    'M8,1 L22,1 L30,15 L22,29 L8,29 L0,15 Z',
    'M15,0 L19,11 L30,11 L21,18 L25,30 L15,23 L5,30 L9,18 L0,11 L11,11 Z',
    'M15,0 L30,15 L15,30 L0,15 Z',
    'M11,0 L19,0 L19,11 L30,11 L30,19 L19,19 L19,30 L11,30 L11,19 L0,19 L0,11 L11,11 Z'
)
$snippets = @(
    'while (music.isPlaying()) { lyrics.next(); }',
    'const vibe = await player.load(song);',
    'if (beat.drop) screen.shake(100);',
    'for (let i = 0; i < chorus.length; i++)',
    '<lyric mode="cinematic" glow="true"/>',
    'def play(song): return feel(song)',
    'SELECT * FROM memories WHERE song = now;',
    'git commit -m "new high score"'
)

function New-Shape([double]$size) {
    $shape = New-Object System.Windows.Shapes.Path
    $shape.Data = [System.Windows.Media.Geometry]::Parse($shapeData[$rand.Next($shapeData.Count)])
    $shape.Stretch = 'Uniform'
    $shape.Width = $size; $shape.Height = $size
    $shape.Stroke = $fxBrush
    $shape.StrokeThickness = 2
    $shape.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    $shape
}
# every endless loop is remembered so it can be stopped at once when the effects are rebuilt or put to sleep
$script:fxAnimated = New-Object System.Collections.ArrayList
$script:bmpCache = New-Object System.Windows.Media.BitmapCache
$script:bmpCache.Freeze()
function Start-Loop($target, $property, [double]$from, [double]$to, [double]$seconds) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($from, $to, (New-Object System.Windows.Duration([TimeSpan]::FromSeconds($seconds))))
    $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $a.BeginTime = [TimeSpan]::FromSeconds(-$rand.NextDouble() * $seconds)
    $fps = [Math]::Max(5, [Math]::Min(60, [int]$cfg.fxFps))
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, $fps)
    $target.BeginAnimation($property, $a)
    [void]$script:fxAnimated.Add(@($target, $property))
}
# slide an element with a render transform: nothing has to be laid out again on every frame
function Start-Slide($element, [bool]$vertical, [double]$from, [double]$to, [double]$seconds) {
    $shift = New-Object System.Windows.Media.TranslateTransform
    $element.RenderTransform = $shift
    $property = if ($vertical) { [System.Windows.Media.TranslateTransform]::YProperty } else { [System.Windows.Media.TranslateTransform]::XProperty }
    Start-Loop $shift $property $from $to $seconds
}
function New-Code([string]$text, [double]$size, [double]$opacity) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text
    $t.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas')
    $t.FontSize = $size
    $t.Foreground = $fxBrush
    $t.Opacity = $opacity
    # the letters are drawn once and only the picture moves (not while the rainbow recolours them every frame)
    if (-not $cfg.rainbow) { $t.CacheMode = $script:bmpCache }
    $t
}
function Update-Effects {
    $w = $window.Width; $h = $window.Height
    $on = $window.IsVisible -and -not $script:fxSleep
    $key = "$w|$h|$($cfg.fxCode)|$($cfg.fxShapes)|$($cfg.rainbow)|$($cfg.fxFps)|$on"
    if ($key -eq $script:fxKey) { return }
    $script:fxKey = $key
    foreach ($item in $script:fxAnimated) { $item[0].BeginAnimation($item[1], $null) }
    $script:fxAnimated.Clear()
    $fx.Children.Clear()
    if (-not $on) { return }
    if ($cfg.fxCode) {
        # matrix style rain
        $columns = [Math]::Min(28, [int]($w / 55))
        for ($i = 0; $i -lt $columns; $i++) {
            $chars = for ($c = 0; $c -lt 12; $c++) { '01{}<>/;=#$+*'[$rand.Next(13)] }
            $t = New-Code ($chars -join "`n") 13 (0.2 + $rand.NextDouble() * 0.3)
            [System.Windows.Controls.Canvas]::SetLeft($t, ($i + $rand.NextDouble()) * $w / $columns)
            [void]$fx.Children.Add($t)
            Start-Slide $t $true -200 $h (3 + $rand.NextDouble() * 5)
        }
        # code lines gliding across
        for ($i = 0; $i -lt 4; $i++) {
            $t = New-Code $snippets[$rand.Next($snippets.Count)] 15 0.5
            [System.Windows.Controls.Canvas]::SetTop($t, 8 + $i * ($h - 36) / 3)
            [void]$fx.Children.Add($t)
            if ($i % 2) { Start-Slide $t $false -380 $w (12 + $rand.Next(10)) }
            else { Start-Slide $t $false $w -380 (12 + $rand.Next(10)) }
        }
    }
    if ($cfg.fxShapes) {
        for ($i = 0; $i -lt 18; $i++) {
            $shape = New-Shape (10 + $rand.Next(28))
            $shape.Opacity = 0.25 + $rand.NextDouble() * 0.45
            if (-not $cfg.rainbow) { $shape.CacheMode = $script:bmpCache }
            $spin = New-Object System.Windows.Media.RotateTransform
            $slide = New-Object System.Windows.Media.TranslateTransform
            $chain = New-Object System.Windows.Media.TransformGroup
            $chain.Children.Add($spin)
            $chain.Children.Add($slide)
            $shape.RenderTransform = $chain
            [System.Windows.Controls.Canvas]::SetLeft($shape, $rand.NextDouble() * $w)
            [void]$fx.Children.Add($shape)
            Start-Loop $slide ([System.Windows.Media.TranslateTransform]::YProperty) $h -40 (5 + $rand.NextDouble() * 9)
            Start-Loop $spin ([System.Windows.Media.RotateTransform]::AngleProperty) 0 360 (3 + $rand.NextDouble() * 8)
        }
    }
}

# a fixed pool of shapes is reused for the burst on every new line
$pool = for ($i = 0; $i -lt 16; $i++) {
    $shape = New-Shape (12 + $rand.Next(16))
    $shape.Opacity = 0
    $shift = New-Object System.Windows.Media.TranslateTransform
    $shape.RenderTransform = $shift
    [void]$burst.Children.Add($shape)
    [pscustomobject]@{ shape = $shape; shift = $shift }
}
function Start-Burst {
    if (-not $cfg.fxShapes -or -not $window.IsVisible) { return }
    $cx = $window.Width / 2; $cy = $window.Height / 2
    for ($i = 0; $i -lt $pool.Count; $i++) {
        $angle = 2 * [Math]::PI * $i / $pool.Count
        $reach = 0.5 + $rand.NextDouble() * 0.5
        [System.Windows.Controls.Canvas]::SetLeft($pool[$i].shape, $cx)
        [System.Windows.Controls.Canvas]::SetTop($pool[$i].shape, $cy)
        $pool[$i].shift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-Anim 0 ([Math]::Cos($angle) * $window.Width * 0.4 * $reach) 900))
        $pool[$i].shift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Anim 0 ([Math]::Sin($angle) * $window.Height * 0.5 * $reach) 900))
        $pool[$i].shape.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0.9 0 900))
    }
}

# ---------- Lyric animation variants ----------
# x y = start offset, sx sy = start scale, r = rotation, k = skew, b = blur
$library = [ordered]@{
    'Gerak' = @(
        @{ name = 'Naik'; y = 40 }, @{ name = 'Turun'; y = -40 },
        @{ name = 'Geser kiri'; x = -300; b = 8 }, @{ name = 'Geser kanan'; x = 300; b = 8 },
        @{ name = 'Pojok atas'; x = -250; y = -120 }, @{ name = 'Pojok bawah'; x = 250; y = 120 },
        @{ name = 'Roket'; y = 220; sx = 0.6; sy = 1.8; b = 10 }, @{ name = 'Meteor'; x = 350; y = -160; k = -30; b = 14 },
        @{ name = 'Pantul'; y = -90; ease = 'bounce' }, @{ name = 'Jatuh berat'; y = -220; sy = 1.6; ease = 'bounce' },
        @{ name = 'Tarik karet'; x = -260; ease = 'elastic' }, @{ name = 'Rem mendadak'; x = 320; k = -28; ease = 'back' },
        @{ name = 'Naik jauh'; y = 160; b = 16 }, @{ name = 'Turun jauh'; y = -160; b = 16 },
        @{ name = 'Luncur kiri'; x = -500; ease = 'back' }, @{ name = 'Luncur kanan'; x = 500; ease = 'back' },
        @{ name = 'Diagonal naik'; x = -180; y = 140; ease = 'back' }, @{ name = 'Diagonal turun'; x = 180; y = -140; ease = 'back' },
        @{ name = 'Pantul samping'; x = -340; ease = 'bounce' }, @{ name = 'Pegas'; y = 110; ease = 'elastic' })
    'Ukuran' = @(
        @{ name = 'Zoom besar'; sx = 2.0; sy = 2.0; b = 18 }, @{ name = 'Zoom kecil'; sx = 0.2; sy = 0.2 },
        @{ name = 'Pop'; sx = 0.4; sy = 0.4; ease = 'back' }, @{ name = 'Karet'; sx = 1.5; sy = 0.4; ease = 'elastic' },
        @{ name = 'Membentang'; sx = 2.4; b = 10 }, @{ name = 'Menjulang'; sy = 2.6; sx = 0.6; ease = 'back' },
        @{ name = 'Ledakan'; sx = 3.5; sy = 3.5; b = 30 }, @{ name = 'Detak'; sx = 1.35; sy = 1.35; ease = 'elastic' },
        @{ name = 'Lembut'; sx = 1.02; sy = 1.02; b = 12 }, @{ name = 'Fokus'; b = 40; sx = 1.1; sy = 1.1 },
        @{ name = 'Raksasa'; sx = 5; sy = 5; b = 8 }, @{ name = 'Titik'; sx = 0.01; sy = 0.01; ease = 'back' },
        @{ name = 'Gepeng'; sx = 1.8; sy = 0.05; ease = 'bounce' }, @{ name = 'Kurus'; sx = 0.05; sy = 1.8; ease = 'elastic' },
        @{ name = 'Balon'; sx = 0.3; sy = 0.3; ease = 'elastic' }, @{ name = 'Kabut'; b = 70 })
    'Putar' = @(
        @{ name = 'Flip vertikal'; sy = 0.01 }, @{ name = 'Flip horizontal'; sx = 0.01 },
        @{ name = 'Koin'; sx = -1; ease = 'back' }, @{ name = 'Putar'; r = -25; sx = 0.6; sy = 0.6; ease = 'back' },
        @{ name = 'Terbalik'; r = 180 }, @{ name = 'Spiral'; r = 360; sx = 0.1; sy = 0.1 },
        @{ name = 'Pusaran'; r = -720; sx = 0.1; sy = 0.1; b = 12 }, @{ name = 'Pendulum'; r = 14; y = -20; ease = 'elastic' },
        @{ name = 'Engsel'; r = 45; x = -100; y = -60; ease = 'bounce' }, @{ name = 'Jeli'; k = 25; ease = 'elastic' },
        @{ name = 'Miring kiri'; k = 35; x = -120 }, @{ name = 'Miring kanan'; k = -35; x = 120 },
        @{ name = 'Miring vertikal'; j = 25; ease = 'back' }, @{ name = 'Bendera'; j = -18; k = 18; ease = 'elastic' },
        @{ name = 'Ayunan pintu'; j = 40; sx = 0.1 }, @{ name = 'Gasing'; r = 1080; sx = 0.3; sy = 0.3 },
        @{ name = 'Cermin'; sx = -1 }, @{ name = 'Jungkir'; sy = -1; ease = 'back' })
    'Kombo' = @(
        @{ name = 'Komet'; x = -400; y = -200; r = -40; sx = 0.3; sy = 0.3; b = 20 },
        @{ name = 'Tornado'; y = 200; r = 540; sx = 0.1; sy = 0.1; b = 10 },
        @{ name = 'Hantaman'; sx = 4; sy = 4; r = 12; ease = 'bounce' },
        @{ name = 'Lempar'; x = 380; y = 140; r = 70; ease = 'back' },
        @{ name = 'Daun jatuh'; x = -90; y = -180; r = -30; k = 20; ease = 'elastic' },
        @{ name = 'Portal'; sx = 0.01; sy = 2.5; b = 35 },
        @{ name = 'Warp'; sx = 4; sy = 0.1; b = 25 },
        @{ name = 'Gempa'; mode = 'glitch'; sx = 1.3; sy = 1.3; ease = 'elastic' },
        @{ name = 'Hacker'; mode = 'decode'; y = 60; k = 15 },
        @{ name = 'Sinema'; sx = 1.25; sy = 1.25; b = 25; mode = 'middle' },
        @{ name = 'Ketik pantul'; mode = 'type'; y = -70; ease = 'bounce' },
        @{ name = 'Kata meloncat'; mode = 'words'; y = 60; ease = 'back' })
    '3D' = @(
        @{ name = 'Dari kedalaman'; sx = 0.04; sy = 0.04; b = 10; d = 6 },
        @{ name = 'Tembus layar'; sx = 6; sy = 6; b = 24; d = 4 },
        @{ name = 'Mundur ke belakang'; sx = 1.9; sy = 1.9; y = 70; d = 5 },
        @{ name = 'Maju ke depan'; sx = 0.45; sy = 0.45; y = -90; d = 5 },
        @{ name = 'Dorong 3D'; sx = 0.85; sy = 0.85; d = 8; ease = 'elastic' },
        @{ name = 'Pop 3D'; sx = 0.3; sy = 0.3; d = 4; ease = 'back' },
        @{ name = 'Engsel atas'; sy = 0.02; oy = 0; ease = 'back' },
        @{ name = 'Engsel bawah'; sy = 0.02; oy = 1; ease = 'back' },
        @{ name = 'Pintu kiri'; sx = 0.02; j = 25; ox = 0 },
        @{ name = 'Pintu kanan'; sx = 0.02; j = -25; ox = 1 },
        @{ name = 'Kubus atas'; sy = 0.02; y = -90; oy = 0; d = 3 },
        @{ name = 'Kubus bawah'; sy = 0.02; y = 90; oy = 1; d = 3 },
        @{ name = 'Kubus kiri'; sx = 0.02; x = -240; j = 20; ox = 0 },
        @{ name = 'Kubus kanan'; sx = 0.02; x = 240; j = -20; ox = 1 },
        @{ name = 'Lantai rebah'; sy = 0.15; sx = 1.5; y = 120; k = -40; oy = 1 },
        @{ name = 'Langit rebah'; sy = 0.15; sx = 1.5; y = -120; k = 40; oy = 0 },
        @{ name = 'Orbit kiri'; x = -320; sx = 0.2; sy = 0.2; j = -18; d = 4 },
        @{ name = 'Orbit kanan'; x = 320; sx = 0.2; sy = 0.2; j = 18; d = 4 },
        @{ name = 'Gulung 3D'; sy = -1; y = -50; d = 5; ease = 'back' },
        @{ name = 'Putar poros'; sx = -1; j = 15; d = 5 },
        @{ name = 'Jatuh ke jurang'; sx = 2.2; sy = 2.2; y = -200; d = 7; ease = 'bounce' },
        @{ name = 'Muncul dari tanah'; sy = 0.01; y = 90; oy = 1; d = 7; ease = 'elastic' },
        @{ name = 'Terowongan'; sx = 0.02; sy = 0.02; r = 200; b = 18; d = 8 },
        @{ name = 'Pusaran dalam'; sx = 0.05; sy = 0.05; r = -360; d = 6 },
        @{ name = 'Buka buku'; sx = 0.02; k = 20; ease = 'back' },
        @{ name = 'Lipat diagonal'; sx = 0.1; sy = 0.1; k = 45; j = 20; ox = 0; oy = 0 },
        @{ name = 'Hologram'; sy = 0.04; sx = 1.8; b = 16; mode = 'glitch' },
        @{ name = 'Decode 3D'; sx = 0.4; sy = 0.4; d = 6; mode = 'decode' },
        @{ name = 'Ketik 3D'; y = 50; d = 6; mode = 'type' },
        @{ name = 'Kata 3D'; sx = 1.6; sy = 1.6; d = 4; mode = 'words' })
    'Huruf' = @(
        @{ name = 'Mesin ketik'; mode = 'type' }, @{ name = 'Dari kanan'; mode = 'right' },
        @{ name = 'Dari tengah'; mode = 'middle' }, @{ name = 'Per kata'; mode = 'words' },
        @{ name = 'Decode kode'; mode = 'decode' }, @{ name = 'Biner'; mode = 'binary' },
        @{ name = 'Bintang'; mode = 'stars' }, @{ name = 'Glitch'; mode = 'glitch' },
        @{ name = 'Gelombang huruf'; mode = 'wave' }, @{ name = 'Acak huruf'; mode = 'shuffle' },
        @{ name = 'Besar kecil'; mode = 'case' }, @{ name = 'Kedip'; mode = 'blink' },
        @{ name = 'Decode mundur'; mode = 'backdecode' }, @{ name = 'Decode dari tepi'; mode = 'edges' },
        @{ name = 'Blok piksel'; mode = 'blocks' }, @{ name = 'Nada musik'; mode = 'notes' },
        @{ name = 'Titik-titik'; mode = 'dots' }, @{ name = 'Angka acak'; mode = 'digits' },
        @{ name = 'Kursor blok'; mode = 'cursor' }, @{ name = 'Huruf terbalik'; mode = 'reverse' },
        @{ name = 'Hex'; mode = 'hex' }, @{ name = 'Simbol'; mode = 'symbols' },
        @{ name = 'Garis'; mode = 'lines' }, @{ name = 'Alfabet acak'; mode = 'alpha' },
        @{ name = 'Bulatan'; mode = 'circles' }, @{ name = 'Panah'; mode = 'arrows' },
        @{ name = 'Acak urut'; mode = 'randreveal' })
    # cps = typing speed in letters per second, pop = start size of the pop, peak = how far it overshoots
    'Ketik & Pop' = @(
        @{ name = 'Typewriter'; mode = 'typewriter' }, @{ name = 'Typewriter pelan'; mode = 'typewriter'; cps = 18 },
        @{ name = 'Typewriter cepat'; mode = 'typewriter'; cps = 75 }, @{ name = 'Typewriter + Pop'; mode = 'typepop' },
        @{ name = 'Typewriter naik'; mode = 'typewriter'; y = 36 }, @{ name = 'Typewriter 3D'; mode = 'typewriter'; d = 5 },
        @{ name = 'Scale Pop'; pop = 0.15; peak = 1.22 }, @{ name = 'Scale Pop lembut'; pop = 0.6; peak = 1.08 },
        @{ name = 'Scale Pop kata'; mode = 'popwords' }, @{ name = 'Scale Pop blur'; pop = 0.3; peak = 1.18; b = 18 },
        @{ name = 'Scale Pop 3D'; pop = 0.2; peak = 1.2; d = 5 }, @{ name = 'Scale Pop putar'; pop = 0.2; peak = 1.2; r = -12 },
        @{ name = 'Typewriter blur'; mode = 'typewriter'; b = 14 }, @{ name = 'Typewriter turun'; mode = 'typewriter'; y = -36 },
        @{ name = 'Typewriter Pop 3D'; mode = 'typepop'; d = 5 }, @{ name = 'Scale Pop kata blur'; mode = 'popwords'; b = 12 },
        @{ name = 'Scale Pop elastis'; pop = 0.1; peak = 1.35 }, @{ name = 'Scale Pop kecil'; pop = 0.5; peak = 1.04 })
    # lyric typed as source code; lang = js / py / cpp / html / mix (a different one on every line)
    'Ngoding' = @(
        @{ name = 'Ngoding JavaScript'; mode = 'code'; lang = 'js' }, @{ name = 'Ngoding Python'; mode = 'code'; lang = 'py' },
        @{ name = 'Ngoding C++'; mode = 'code'; lang = 'cpp' }, @{ name = 'Ngoding HTML'; mode = 'code'; lang = 'html' },
        @{ name = 'Ngoding campur'; mode = 'code'; lang = 'mix' })
    'Energi' = @(
        @{ name = 'Hentakan'; sy = 0.2; sx = 1.3; ease = 'bounce' }, @{ name = 'Tendang kiri'; x = -420; r = -25; ease = 'back' },
        @{ name = 'Tendang kanan'; x = 420; r = 25; ease = 'back' }, @{ name = 'Salto depan'; r = 360; y = 60; ease = 'back' },
        @{ name = 'Salto belakang'; r = -360; y = 60; ease = 'back' }, @{ name = 'Bom waktu'; sx = 6; sy = 6; b = 40; ease = 'bounce' },
        @{ name = 'Zig-zag'; x = 200; y = -80; k = 20; ease = 'elastic' }, @{ name = 'Slinki'; sy = 0.2; ease = 'elastic' },
        @{ name = 'Spotlight'; b = 50; sx = 0.85; sy = 0.85 }, @{ name = 'Lonceng'; r = 30; y = -60; ox = 0.5; oy = 0; ease = 'elastic' },
        @{ name = 'Lemparan atas'; y = 300; sx = 0.3; sy = 2; b = 12 }, @{ name = 'Terjun payung'; y = -260; sx = 0.7; sy = 0.7; ease = 'elastic' },
        @{ name = 'Ombak'; x = -100; k = -40; ease = 'elastic' }, @{ name = 'Bumerang'; x = 500; r = 540; sx = 0.2; sy = 0.2; ease = 'back' },
        @{ name = 'Sentak'; sx = 1.9; sy = 0.5; ease = 'bounce' }, @{ name = 'Gelembung'; y = 140; sx = 0.1; sy = 0.1; ease = 'elastic' },
        @{ name = 'Cermin pecah'; sx = -1.4; sy = 1.4; j = 30; ease = 'back' }, @{ name = 'Meluncur miring'; x = -450; k = 45; ease = 'back' },
        @{ name = 'Putaran kartu'; j = 60; sx = 0.05; ox = 0; ease = 'back' }, @{ name = 'Muncul bergetar'; mode = 'glitch'; sx = 1.1; sy = 1.1; ease = 'elastic' },
        @{ name = 'Tirai naik'; sy = 0.02; oy = 1; ease = 'back' }, @{ name = 'Tirai turun'; sy = 0.02; oy = 0; ease = 'back' },
        @{ name = 'Ketapel'; x = -360; y = 160; sx = 0.4; sy = 0.4; ease = 'elastic' }, @{ name = 'Jatuh miring'; y = -200; r = 18; k = -15; ease = 'bounce' })
    # collage = every word gets its own size; big = size of the star word; tilt = resting angle; even = no random sizes
    # dir = h / mix (some words stand upright) / v; vcount = upright words; vside = l / r; align = start / center / end / mix; enter = four (from all sides); twotone = alternate colours
    'Kolase' = @(
        @{ name = 'Kolase kinetik'; collage = 1 }, @{ name = 'Kolase miring'; collage = 1; tilt = 7 },
        @{ name = 'Kolase besar'; collage = 1; big = 3.4 }, @{ name = 'Kolase rapi'; collage = 1; even = 1 },
        @{ name = 'Kolase campur'; collage = 1; dir = 'mix' }, @{ name = 'Kolase tegak'; collage = 1; dir = 'mix'; vcount = 2; big = 3 },
        @{ name = 'Kolase vertikal'; collage = 1; dir = 'v'; even = 1 }, @{ name = 'Kolase acak arah'; collage = 1; dir = 'mix'; align = 'mix'; enter = 'four' },
        @{ name = 'Kolase dua warna'; collage = 1; dir = 'mix'; twotone = 1 }, @{ name = 'Kolase miring campur'; collage = 1; dir = 'mix'; tilt = 6 },
        @{ name = 'Kolase rata kiri'; collage = 1; align = 'start' }, @{ name = 'Kolase rata kanan'; collage = 1; dir = 'mix'; align = 'end'; vside = 'l' },
        @{ name = 'Kolase variatif'; collage = 1; dir = 'mix'; align = 'mix'; enter = 'four'; twotone = 1; tilt = 5; vcount = 2 },
        @{ name = 'Kolase komik'; collage = 1; comic = 'campur'; tilt = 6; enter = 'four' },
        @{ name = 'Kolase komik ledakan'; collage = 1; comic = 'ledakan'; big = 3; tilt = 5 },
        @{ name = 'Kolase komik balon'; collage = 1; comic = 'balon'; even = 1; align = 'mix' },
        @{ name = 'Kolase komik rame'; collage = 1; comic = 'rame'; tilt = 7; enter = 'four' })
    # Instagram: ig = 1; flow = both (typed in the comment box, posted, then flies into the profile note) / comment / note; theme = dark (default) / light
    'Instagram' = @(
        @{ name = 'Komentar IG ke Note'; ig = 1; flow = 'both' }, @{ name = 'Komentar IG ke Note terang'; ig = 1; flow = 'both'; theme = 'light' },
        @{ name = 'Komentar IG saja'; ig = 1; flow = 'comment' }, @{ name = 'Komentar IG saja terang'; ig = 1; flow = 'comment'; theme = 'light' },
        @{ name = 'Note IG'; ig = 1; flow = 'note' }, @{ name = 'Note IG terang'; ig = 1; flow = 'note'; theme = 'light' },
        # random = every comment gets a made-up user name and its own profile picture (files of the "images" folder or random colours)
        @{ name = 'Komentar IG ke Note acak'; ig = 1; flow = 'both'; random = 1 }, @{ name = 'Komentar IG ke Note acak terang'; ig = 1; flow = 'both'; random = 1; theme = 'light' },
        @{ name = 'Komentar IG saja acak'; ig = 1; flow = 'comment'; random = 1 }, @{ name = 'Komentar IG saja acak terang'; ig = 1; flow = 'comment'; random = 1; theme = 'light' })
    # VS Code: vs = 1; lang = js / py / cpp / html / random (one language per song); theme = dark (default) / light
    'VS Code' = @(
        @{ name = 'VS Code JavaScript'; vs = 1; lang = 'js' }, @{ name = 'VS Code JavaScript terang'; vs = 1; lang = 'js'; theme = 'light' },
        @{ name = 'VS Code Python'; vs = 1; lang = 'py' }, @{ name = 'VS Code Python terang'; vs = 1; lang = 'py'; theme = 'light' },
        @{ name = 'VS Code C++'; vs = 1; lang = 'cpp' }, @{ name = 'VS Code C++ terang'; vs = 1; lang = 'cpp'; theme = 'light' },
        @{ name = 'VS Code HTML'; vs = 1; lang = 'html' }, @{ name = 'VS Code HTML terang'; vs = 1; lang = 'html'; theme = 'light' },
        @{ name = 'VS Code acak bahasa'; vs = 1; lang = 'random' }, @{ name = 'VS Code acak bahasa terang'; vs = 1; lang = 'random'; theme = 'light' })
    # Liquid: liq = kind of the liquid entrance of the lyric (see $script:liquidKinds); liquid = 1 gives the Instagram / VS Code window a liquid look
    'Liquid' = @(
        @{ name = 'Jeli cair'; liq = 'jelly' }, @{ name = 'Tetes jatuh'; liq = 'drop'; oy = 1 },
        @{ name = 'Mencair'; liq = 'melt'; oy = 1; b = 24 }, @{ name = 'Riak air'; liq = 'ripple' },
        @{ name = 'Gelembung naik'; liq = 'bubble' }, @{ name = 'Terisi cairan'; liq = 'fill'; oy = 1; b = 10 },
        @{ name = 'Cipratan'; liq = 'splash' }, @{ name = 'Pusaran cair'; liq = 'swirl'; b = 12 },
        @{ name = 'Cair mengalir'; liq = 'sway'; ox = 0 }, @{ name = 'Goyang cair'; liq = 'wobble' },
        @{ name = 'VS Code liquid'; vs = 1; lang = 'js'; liquid = 1 }, @{ name = 'VS Code liquid terang'; vs = 1; lang = 'js'; theme = 'light'; liquid = 1 },
        @{ name = 'VS Code liquid acak bahasa'; vs = 1; lang = 'random'; liquid = 1 },
        @{ name = 'Komentar IG ke Note liquid'; ig = 1; flow = 'both'; liquid = 1 }, @{ name = 'Komentar IG ke Note liquid terang'; ig = 1; flow = 'both'; theme = 'light'; liquid = 1 },
        @{ name = 'Komentar IG saja liquid'; ig = 1; flow = 'comment'; liquid = 1 }, @{ name = 'Note IG liquid'; ig = 1; flow = 'note'; liquid = 1 })
    'Spesial' = @(
        @{ name = 'Tada'; liq = 'tada' },
        @{ name = 'Detak jantung'; liq = 'heartbeat' },
        @{ name = 'Lonceng ayun'; liq = 'swing'; oy = 0 },
        @{ name = 'Karet gelang'; liq = 'rubber' },
        @{ name = 'Agar-agar'; liq = 'jello' },
        @{ name = 'Membal masuk'; liq = 'bouncein' },
        @{ name = 'Menggelinding'; liq = 'rollin' },
        @{ name = 'Secepat kilat'; liq = 'speed' },
        @{ name = 'Balik kartu'; liq = 'flip3' },
        @{ name = 'Jatuh ayun'; liq = 'dropswing' },
        @{ name = 'Terjang layar'; liq = 'zoomrush' },
        @{ name = 'Daun gugur'; liq = 'float' },
        @{ name = 'Stempel'; liq = 'stamp' },
        @{ name = 'Bumerang lentur'; liq = 'boomerang' },
        @{ name = 'Tarik napas'; liq = 'breathe' },
        @{ name = 'Geleng-geleng'; liq = 'shake' })
    # letters are solved from left to right out of a changing alphabet
    'Sandi' = @(
        @{ name = 'Sandi Matrix'; mode = 'matrix' }, @{ name = 'Sandi Braille'; mode = 'braille' },
        @{ name = 'Sandi Morse'; mode = 'morse' }, @{ name = 'Sandi Rune'; mode = 'rune' },
        @{ name = 'Sandi Yunani'; mode = 'greek' }, @{ name = 'Matrix jatuh'; mode = 'matrix'; y = -60 },
        @{ name = 'Braille zoom'; mode = 'braille'; sx = 1.6; sy = 1.6; b = 12 }, @{ name = 'Rune bangkit'; mode = 'rune'; y = 60; ease = 'back' })
}
$anims = @($library.Values | ForEach-Object { $_ })
$animNames = @($anims | ForEach-Object { $_.name })
$script:shownText = ''
$script:target = ''
$script:mode = ''
$script:step = 0
$script:steps = 14
$script:variant = -1
$script:lastDecode = [long]0
# ---------- liquid entrances of the lyric (category "Liquid") ----------
# every kind is a list of key moments (t = 0..1 of ms); values are the transform at that moment.
# x y = move, sx sy = scale, r = rotate, k = skew (all relative to the rest position, scaled by the "strength" setting)
$script:liquidKinds = @{
    jelly  = @{ ms = 1100; t = @(0, 0.25, 0.45, 0.65, 0.82, 1)
                sx = @(0.2, 1.22, 0.88, 1.08, 0.97, 1); sy = @(0.2, 0.8, 1.14, 0.94, 1.03, 1) }
    drop   = @{ ms = 1300; t = @(0, 0.36, 0.46, 0.62, 0.78, 0.9, 1)
                y = @(-220, 0, 10, -14, 0, -2, 0); sx = @(0.82, 0.86, 1.4, 0.92, 1.05, 0.99, 1); sy = @(1.4, 1.35, 0.6, 1.14, 0.95, 1.02, 1) }
    melt   = @{ ms = 1200; t = @(0, 0.35, 0.6, 0.82, 1)
                y = @(34, 8, -3, 1, 0); sx = @(1.35, 1.12, 0.95, 1.04, 1); sy = @(0.65, 0.9, 1.07, 0.98, 1) }
    ripple = @{ ms = 1200; t = @(0, 0.3, 0.52, 0.72, 0.88, 1)
                x = @(-70, 22, -9, 4, -1, 0); k = @(-18, 13, -8, 4, -1.5, 0); sy = @(0.55, 1.14, 0.95, 1.03, 0.99, 1) }
    bubble = @{ ms = 1200; t = @(0, 0.45, 0.65, 0.85, 1)
                y = @(150, -20, 8, -2, 0); sx = @(0.5, 1.1, 0.95, 1.03, 1); sy = @(0.5, 0.92, 1.06, 0.98, 1) }
    fill   = @{ ms = 1300; t = @(0, 0.5, 0.7, 0.86, 1)
                sx = @(1.25, 1.0, 1.04, 0.99, 1); sy = @(0.02, 1.1, 0.95, 1.02, 1) }
    splash = @{ ms = 1200; t = @(0, 0.28, 0.5, 0.7, 0.86, 1)
                y = @(60, -30, 10, -3, 1, 0); r = @(-25, 12, -6, 2, -0.5, 0)
                sx = @(0.05, 1.5, 0.85, 1.12, 0.96, 1); sy = @(0.05, 1.5, 0.85, 1.12, 0.96, 1) }
    swirl  = @{ ms = 1300; t = @(0, 0.45, 0.65, 0.82, 1)
                r = @(-180, 14, -6, 2, 0); k = @(20, -8, 3, -1, 0); sx = @(0.05, 1.0, 0.95, 1.02, 1); sy = @(0.05, 1.0, 0.95, 1.02, 1) }
    sway   = @{ ms = 1200; t = @(0, 0.35, 0.55, 0.75, 1)
                x = @(-300, 40, -12, 4, 0); k = @(30, -12, 5, -2, 0); sx = @(1.4, 0.9, 1.05, 0.99, 1) }
    wobble = @{ ms = 1700; t = @(0, 0.12, 0.27, 0.42, 0.57, 0.72, 0.86, 1)
                sx = @(0.6, 1.15, 0.88, 1.1, 0.93, 1.05, 0.98, 1); sy = @(0.6, 0.88, 1.14, 0.92, 1.08, 0.96, 1.02, 1) }
    # category "Spesial"
    tada      = @{ ms = 1200; t = @(0, 0.12, 0.26, 0.4, 0.54, 0.68, 0.82, 1)
                sx = @(0.7, 0.9, 1.15, 1.12, 1.12, 1.1, 1.05, 1); sy = @(0.7, 0.9, 1.15, 1.12, 1.12, 1.1, 1.05, 1); r = @(0, -5, 5, -5, 4, -3, 1, 0) }
    heartbeat = @{ ms = 1300; t = @(0, 0.14, 0.28, 0.42, 0.62, 1)
                sx = @(0.8, 1.22, 0.98, 1.18, 1.0, 1); sy = @(0.8, 1.22, 0.98, 1.18, 1.0, 1) }
    swing     = @{ ms = 1400; t = @(0, 0.2, 0.4, 0.6, 0.8, 1)
                r = @(22, -15, 10, -5, 2, 0); x = @(-30, 18, -10, 5, -2, 0) }
    rubber    = @{ ms = 1100; t = @(0, 0.3, 0.4, 0.5, 0.65, 0.75, 1)
                sx = @(0.4, 1.3, 0.75, 1.15, 0.95, 1.05, 1); sy = @(1.6, 0.72, 1.25, 0.85, 1.05, 0.96, 1) }
    jello     = @{ ms = 1200; t = @(0, 0.22, 0.34, 0.46, 0.58, 0.7, 0.82, 1)
                k = @(-35, -24, 17, -11, 7, -4, 2, 0); sx = @(0.8, 1.05, 1, 1, 1, 1, 1, 1) }
    bouncein  = @{ ms = 1100; t = @(0, 0.2, 0.4, 0.6, 0.8, 1)
                sx = @(0.1, 1.15, 0.9, 1.05, 0.98, 1); sy = @(0.1, 1.15, 0.9, 1.05, 0.98, 1) }
    rollin    = @{ ms = 1100; t = @(0, 0.6, 0.8, 1)
                x = @(-500, 20, -6, 0); r = @(-360, 8, -3, 0) }
    speed     = @{ ms = 900; t = @(0, 0.6, 0.75, 0.9, 1)
                x = @(500, -30, 10, -3, 0); k = @(35, -18, 7, -2, 0); sx = @(1.5, 0.9, 1.03, 0.99, 1) }
    flip3     = @{ ms = 1200; t = @(0, 0.25, 0.45, 0.65, 0.82, 1)
                sx = @(0.02, 1.15, 0.6, 1.08, 0.92, 1); k = @(12, -8, 5, -2, 1, 0) }
    dropswing = @{ ms = 1500; t = @(0, 0.3, 0.45, 0.6, 0.75, 0.88, 1)
                y = @(-300, 0, -40, 0, -12, 0, 0); r = @(-14, 9, -7, 4, -2, 1, 0) }
    zoomrush  = @{ ms = 1000; t = @(0, 0.45, 0.65, 0.82, 1)
                sx = @(4.5, 0.82, 1.1, 0.97, 1); sy = @(4.5, 0.82, 1.1, 0.97, 1) }
    float     = @{ ms = 1800; t = @(0, 0.2, 0.4, 0.6, 0.8, 1)
                y = @(-160, -110, -70, -35, -10, 0); x = @(90, -70, 45, -25, 10, 0); r = @(16, -13, 9, -5, 2, 0) }
    stamp     = @{ ms = 800; t = @(0, 0.5, 0.62, 0.78, 1)
                sx = @(2.8, 0.94, 1.06, 0.99, 1); sy = @(2.8, 0.94, 1.06, 0.99, 1); r = @(-18, -5, -3, -1, 0) }
    boomerang = @{ ms = 1400; t = @(0, 0.35, 0.55, 0.72, 0.87, 1)
                x = @(420, -90, 45, -20, 8, 0); y = @(-90, 20, -8, 3, -1, 0); r = @(200, -22, 11, -5, 2, 0); sx = @(0.2, 1.08, 0.96, 1.02, 1, 1); sy = @(0.2, 1.08, 0.96, 1.02, 1, 1) }
    breathe   = @{ ms = 2000; t = @(0, 0.45, 0.7, 1)
                sx = @(0.82, 1.08, 0.97, 1); sy = @(0.82, 1.08, 0.97, 1); y = @(24, -6, 2, 0) }
    shake     = @{ ms = 1000; t = @(0, 0.12, 0.26, 0.4, 0.54, 0.68, 0.82, 1)
                x = @(-60, 48, -36, 26, -18, 10, -4, 0) }
}
# damped key frames: values at the moments times[i] * ms (+ delay)
function New-LiquidKeys($values, $times, [double]$ms, [int]$delay = 0) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    for ($i = 0; $i -lt $values.Count; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds([Math]::Round($ms * [double]$times[$i])))
        $frame = New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame([double]$values[$i], $time)
        $frame.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
        [void]$a.KeyFrames.Add($frame)
    }
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [int]$cfg.animFps)
    $a
}
# the lyric text itself: runs after the normal entrance of Show-Line and replaces the moves it started
function Start-LiquidText([string]$kind, [double]$speed) {
    $d = $script:liquidKinds[$kind]
    if (-not $d) { return }
    $amp = [Math]::Max(0.2, [Math]::Min(2.0, [double]$cfg.strength / 100))
    $ms = [double]$d['ms'] / [Math]::Max(0.3, $speed)
    $map = @{
        x  = @($move, [System.Windows.Media.TranslateTransform]::XProperty, 0)
        y  = @($move, [System.Windows.Media.TranslateTransform]::YProperty, 0)
        sx = @($zoom, [System.Windows.Media.ScaleTransform]::ScaleXProperty, 1)
        sy = @($zoom, [System.Windows.Media.ScaleTransform]::ScaleYProperty, 1)
        r  = @($rotate, [System.Windows.Media.RotateTransform]::AngleProperty, 0)
        k  = @($skew, [System.Windows.Media.SkewTransform]::AngleXProperty, 0)
    }
    foreach ($key in $map.Keys) {
        if (-not $d.ContainsKey($key)) { continue }
        $target, $property, $rest = $map[$key]
        $values = @()
        foreach ($v in $d[$key]) {
            $nv = $rest + ([double]$v - $rest) * $amp
            if ($rest -eq 1) { $nv = [Math]::Max(0.02, $nv) }
            $values += $nv
        }
        $target.BeginAnimation($property, (New-LiquidKeys $values $d['t'] $ms))
    }
}

function Get-Ease([string]$kind) {
    $e = switch ($kind) {
        'bounce'  { New-Object System.Windows.Media.Animation.BounceEase -Property @{ Bounces = 2; Bounciness = 3 } }
        'elastic' { New-Object System.Windows.Media.Animation.ElasticEase -Property @{ Oscillations = 2; Springiness = 5 } }
        'back'    { New-Object System.Windows.Media.Animation.BackEase -Property @{ Amplitude = 0.7 } }
        default   { New-Object System.Windows.Media.Animation.CubicEase }
    }
    $e.EasingMode = 'EaseOut'
    $e
}
function Pick($spec, [string]$key, [double]$rest) {
    if (-not $spec.ContainsKey($key)) { return $rest }
    # scale the effect by the "strength" setting
    $value = $rest + ($spec[$key] - $rest) * [double]$cfg.strength / 100
    if ($rest -eq 1 -and $spec[$key] -ge 0) { $value = [Math]::Max(0.01, $value) }
    $value
}
# the whole line pops: from a small size, over the top, and settles at 100%
function Start-ScalePop([double]$from, [double]$peak, [int]$ms) {
    $times = 0.0, 0.55, 0.8, 1.0
    $values = $from, $peak, 0.97, 1.0
    foreach ($property in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
        $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
        for ($i = 0; $i -lt 4; $i++) {
            $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms * $times[$i]))
            $frame = New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame($values[$i], $time)
            $frame.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
            [void]$a.KeyFrames.Add($frame)
        }
        $zoom.BeginAnimation($property, $a)
    }
}
$script:lastSolved = 0
$script:lastCut = -1

# ---------- Kinetic collage: every word gets its own size, a layered shadow, and pops in one by one ----------
$collage = $window.FindName('Collage')
function New-PopFrames([double]$from, [double]$peak, [int]$ms, [int]$delay) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    $times = 0.0, 0.5, 0.78, 1.0
    $values = $from, $peak, 0.97, 1.0
    for ($i = 0; $i -lt 4; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms * $times[$i]))
        $frame = New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame($values[$i], $time)
        $frame.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
        [void]$a.KeyFrames.Add($frame)
    }
    $a
}
# packs items into lines (rows, or columns for upright words): along = length of the item, across = its thickness
function Pack-Lines($along, $across, $ids, [double]$maxAlong, [double]$gap, [double]$lineGap) {
    $lines = New-Object System.Collections.ArrayList
    $cur = New-Object System.Collections.ArrayList
    $len = 0.0; $tooLong = $false
    foreach ($i in @($ids)) {
        if ($along[$i] -gt $maxAlong) { $tooLong = $true }
        $need = $along[$i] + $(if ($cur.Count -gt 0) { $gap } else { 0 })
        if ($cur.Count -gt 0 -and ($len + $need) -gt $maxAlong) {
            [void]$lines.Add($cur)
            $cur = New-Object System.Collections.ArrayList
            $len = 0.0; $need = $along[$i]
        }
        [void]$cur.Add($i); $len += $need
    }
    if ($cur.Count -gt 0) { [void]$lines.Add($cur) }
    $extent = 0.0
    foreach ($line in $lines) {
        $thick = 0.0
        foreach ($i in $line) { $thick = [Math]::Max($thick, $across[$i]) }
        $extent += $thick
    }
    if ($lines.Count -gt 1) { $extent += $lineGap * ($lines.Count - 1) }
    @{ lines = $lines; extent = $extent; tooLong = $tooLong }
}
# puts the packed lines inside a rectangle: rows run left to right, columns top to bottom; the result is the top-left corner of every item
function Place-Lines($pack, $along, $across, [bool]$vertical, [double]$x0, [double]$y0, [double]$boxW, [double]$boxH, [double]$gap, [double]$lineGap, [string]$align, $pos) {
    $offset = if ($vertical) { ($boxW - $pack.extent) / 2 } else { ($boxH - $pack.extent) / 2 }
    $room = if ($vertical) { $boxH } else { $boxW }
    foreach ($line in $pack.lines) {
        $thick = 0.0; $len = 0.0
        foreach ($i in $line) { $thick = [Math]::Max($thick, $across[$i]); $len += $along[$i] }
        $len += $gap * ($line.Count - 1)
        $mode = $align
        if ($mode -eq 'mix') { $mode = ('center', 'start', 'end')[$rand.Next(3)] }
        $start = switch ($mode) { 'start' { 0.0 } 'end' { $room - $len } default { ($room - $len) / 2 } }
        foreach ($i in $line) {
            if ($vertical) { $pos[$i] = @{ x = $x0 + $offset + ($thick - $across[$i]) / 2; y = $y0 + $start } }
            else { $pos[$i] = @{ x = $x0 + $start; y = $y0 + $offset + $thick - $across[$i] } }
            $start += $along[$i] + $gap
        }
        $offset += $thick + $lineGap
    }
}
# ---------- comic shapes for the "Kolase komik" animations ----------
function New-ComicBrush([string]$hex) { New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($hex)) }
# a spiky star centred on (0,0); used for explosions and small sparks
function New-BurstGeometry([double]$rx, [double]$ry, [int]$spikes, [double]$inner) {
    $path = New-Object System.Text.StringBuilder
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    for ($k = 0; $k -lt $spikes * 2; $k++) {
        $angle = [Math]::PI * $k / $spikes
        $r = if ($k % 2) { $inner } else { 0.9 + $rand.NextDouble() * 0.2 }
        $x = ([Math]::Cos($angle) * $rx * $r).ToString('0.#', $inv); $y = ([Math]::Sin($angle) * $ry * $r).ToString('0.#', $inv)
        [void]$path.Append($(if ($k) { 'L' } else { 'M' })).Append("$x,$y ")
    }
    [System.Windows.Media.Geometry]::Parse($path.ToString() + 'Z')
}
# puts a shape on the collage and lets it pop in
function Add-ComicShape($geometry, [string]$fill, [double]$x, [double]$y, [int]$delay, [double]$angle) {
    $shape = New-Object System.Windows.Shapes.Path
    $shape.Data = $geometry
    $shape.Fill = New-ComicBrush $fill
    $shape.Stroke = New-ComicBrush '#FF111111'
    $shape.StrokeThickness = 3
    $shape.StrokeLineJoin = 'Round'
    $scale = New-Object System.Windows.Media.ScaleTransform(0, 0)
    $chain = New-Object System.Windows.Media.TransformGroup
    $chain.Children.Add($scale)
    $chain.Children.Add((New-Object System.Windows.Media.RotateTransform($angle)))
    $shape.RenderTransform = $chain
    [System.Windows.Controls.Canvas]::SetLeft($shape, $x); [System.Windows.Controls.Canvas]::SetTop($shape, $y)
    [void]$collage.Children.Add($shape)
    $ms = [int](450 * 100 / [double]$cfg.speed)
    foreach ($property in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
        $scale.BeginAnimation($property, (New-PopFrames 0 1.2 $ms $delay))
    }
}
# one backdrop for a word whose box has its centre at (cx, cy)
function Add-ComicBackdrop([string]$kind, [double]$cx, [double]$cy, [double]$w, [double]$h, [int]$delay, [string]$color) {
    $angle = $rand.Next(-7, 8)
    if ($kind -eq 'ledakan') {
        Add-ComicShape (New-BurstGeometry ($w * 0.72) ($h * 1.05) 14 0.68) $color $cx $cy $delay $angle
    } elseif ($kind -eq 'balon') {
        # speech bubble: an oval joined with a small tail
        $oval = New-Object System.Windows.Media.EllipseGeometry((New-Object System.Windows.Point(0, 0)), ($w * 0.66), ($h * 0.72))
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        $tail = [System.Windows.Media.Geometry]::Parse([string]::Format($inv, 'M{0},{1} L{2},{3} L{4},{1} Z', (-$w * 0.3), ($h * 0.5), (-$w * 0.42), ($h * 1.02), (-$w * 0.05)))
        $bubble = [System.Windows.Media.Geometry]::Combine($oval, $tail, [System.Windows.Media.GeometryCombineMode]::Union, $null)
        Add-ComicShape $bubble $color $cx $cy $delay ($angle / 2)
    } else {
        # slanted comic panel
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        $a = $w * 0.55; $b = $h * 0.55
        $panel = [System.Windows.Media.Geometry]::Parse([string]::Format($inv, 'M{0},{1} L{2},{3} L{4},{5} L{6},{7} Z', (-$a), (-$b * 0.8), $a, (-$b * 1.1), ($a * 0.94), $b, (-$a * 1.06), ($b * 0.85)))
        Add-ComicShape $panel $color $cx $cy $delay $angle
    }
}
# small sparks and lightning bolts near the corners
function Add-ComicSparks([double]$areaW, [double]$areaH) {
    $bolt = 'M0,-22 L12,-22 L3,-4 L13,-4 L-9,24 L-2,3 L-11,3 Z'
    $k = 0
    foreach ($spot in @(@(0.04, 0.12), @(0.96, 0.10), @(0.05, 0.88), @(0.95, 0.90))) {
        $geometry = if ($k % 2) { [System.Windows.Media.Geometry]::Parse($bolt) } else { New-BurstGeometry 20 20 8 0.45 }
        Add-ComicShape $geometry ('#FFFFE14D', '#FF4DD8FF')[$k % 2] ($areaW * $spot[0]) ($areaH * $spot[1]) (150 + $k * 90) ($rand.Next(-20, 21))
        $k++
    }
}
# round dot pattern (halftone) used as a texture on top of the coloured shapes
function New-DotBrush {
    $dot = New-Object System.Windows.Media.EllipseGeometry((New-Object System.Windows.Point(5, 5)), 2.6, 2.6)
    $drawing = New-Object System.Windows.Media.GeometryDrawing((New-ComicBrush '#55000000'), $null, $dot)
    $brush = New-Object System.Windows.Media.DrawingBrush($drawing)
    $brush.TileMode = 'Tile'
    $brush.ViewportUnits = 'Absolute'; $brush.Viewport = New-Object System.Windows.Rect(0, 0, 10, 10)
    $brush.ViewboxUnits = 'Absolute'; $brush.Viewbox = New-Object System.Windows.Rect(0, 0, 10, 10)
    $brush.Freeze()
    $brush
}
# lays the dot pattern over the shape that was added last, moving together with it
function Add-ComicDots($brush) {
    $under = $collage.Children[$collage.Children.Count - 1]
    $over = New-Object System.Windows.Shapes.Path
    $over.Data = $under.Data; $over.Fill = $brush
    $over.RenderTransform = $under.RenderTransform
    [System.Windows.Controls.Canvas]::SetLeft($over, [System.Windows.Controls.Canvas]::GetLeft($under))
    [System.Windows.Controls.Canvas]::SetTop($over, [System.Windows.Controls.Canvas]::GetTop($under))
    [void]$collage.Children.Add($over)
}
# keeps the last shape beating
function Start-ComicPulse([double]$seconds) {
    $shape = $collage.Children[$collage.Children.Count - 1]
    $beat = New-Object System.Windows.Media.ScaleTransform
    $shape.RenderTransform.Children.Insert(0, $beat)
    foreach ($property in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
        Start-PingPong $beat $property 0.85 1.15 $seconds
    }
}
# everything extra for the busy style: speed lines, clouds of dots, rings and more sparks
function Add-ComicCrowd([double]$areaW, [double]$areaH) {
    $cx = $areaW / 2; $cy = $areaH / 2
    $lines = New-Object System.Text.StringBuilder
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    for ($k = 0; $k -lt 36; $k++) {
        $a = 2 * [Math]::PI * $k / 36 + $rand.NextDouble() * 0.1
        $r = 0.78 + $rand.NextDouble() * 0.2
        [void]$lines.Append([string]::Format($inv, 'M{0:0.#},{1:0.#} L{2:0.#},{3:0.#} L{4:0.#},{5:0.#} Z ',
            ([Math]::Cos($a) * $cx * $r), ([Math]::Sin($a) * $cy * $r),
            ([Math]::Cos($a - 0.025) * $cx * 1.25), ([Math]::Sin($a - 0.025) * $cy * 1.25),
            ([Math]::Cos($a + 0.025) * $cx * 1.25), ([Math]::Sin($a + 0.025) * $cy * 1.25)))
    }
    Add-ComicShape ([System.Windows.Media.Geometry]::Parse($lines.ToString())) '#99FFFFFF' $cx $cy 0 0
    $collage.Children[$collage.Children.Count - 1].StrokeThickness = 0

    # clouds of round dots that get smaller towards the edge
    $k = 0
    foreach ($spot in @(@(0.10, 0.22), @(0.90, 0.20), @(0.14, 0.80), @(0.86, 0.78), @(0.50, 0.04), @(0.50, 0.96))) {
        $cloud = New-Object System.Windows.Media.GeometryGroup
        for ($row = -4; $row -le 4; $row++) {
            for ($col = -4; $col -le 4; $col++) {
                $x = $col * 13 + ($row % 2) * 6.5; $y = $row * 11
                $radius = 6 * (1 - [Math]::Sqrt($x * $x + $y * $y) / 56)
                if ($radius -gt 0.8) { $cloud.Children.Add((New-Object System.Windows.Media.EllipseGeometry((New-Object System.Windows.Point($x, $y)), $radius, $radius))) }
            }
        }
        Add-ComicShape $cloud ('#FFFF4D6D', '#FF22C7F2', '#FFFFD426')[$k % 3] ($areaW * $spot[0]) ($areaH * $spot[1]) ($k * 60) 0
        $collage.Children[$collage.Children.Count - 1].StrokeThickness = 0
        Start-ComicPulse (0.5 + $rand.NextDouble() * 0.4)
        $k++
    }
    # small rings and stars scattered around
    for ($k = 0; $k -lt 10; $k++) {
        $x = $areaW * (0.03 + 0.94 * $rand.NextDouble())
        $y = if ($k % 2) { $areaH * (0.02 + 0.2 * $rand.NextDouble()) } else { $areaH * (0.78 + 0.2 * $rand.NextDouble()) }
        $size = 7 + $rand.Next(10)
        $geometry = if ($k % 3 -eq 0) { New-Object System.Windows.Media.EllipseGeometry((New-Object System.Windows.Point(0, 0)), $size, $size) } else { New-BurstGeometry ($size * 1.5) ($size * 1.5) 5 0.45 }
        Add-ComicShape $geometry ('#FFFFFFFF', '#FFFFE14D', '#FF8BE04E', '#FFFF8A2A')[$k % 4] $x $y ($k * 70) ($rand.Next(-30, 31))
        Start-ComicPulse (0.35 + $rand.NextDouble() * 0.5)
    }
}
# comic lettering: thick black outline with the lyric colour on top
function Add-ComicText($cell, $block, [double]$size) {
    $block.Opacity = 0
    $face = New-Object System.Windows.Media.Typeface($block.FontFamily, $block.FontStyle, $block.FontWeight, [System.Windows.FontStretches]::Normal)
    $formatted = New-Object System.Windows.Media.FormattedText($block.Text, [System.Globalization.CultureInfo]::CurrentUICulture, [System.Windows.FlowDirection]::LeftToRight, $face, $size, [System.Windows.Media.Brushes]::White)
    $geometry = $formatted.BuildGeometry((New-Object System.Windows.Point(0, 0)))
    foreach ($layer in 'outline', 'ink') {
        $path = New-Object System.Windows.Shapes.Path
        $path.Data = $geometry
        if ($layer -eq 'outline') {
            $path.Stroke = New-ComicBrush '#FF111111'; $path.StrokeThickness = [Math]::Max([double]4, $size * 0.16)
            $path.StrokeLineJoin = 'Round'; $path.Fill = $path.Stroke
        } else { $path.Fill = $fillBrush }
        [void]$cell.Children.Add($path)
    }
}
function Build-Collage([string]$text, $spec) {
    $collage.Children.Clear()
    $words = @($text -split '\s+' | Where-Object { $_ } | ForEach-Object { $_.ToUpper() })
    $count = $words.Count
    if ($count -eq 0) { return }
    $speed = [double]$cfg.speed / 100
    $areaW = [Math]::Max([double]100, $window.Width - 60)
    $areaH = [Math]::Max([double]80, $window.Height - 100)
    $collage.Width = $areaW; $collage.Height = $areaH
    $safe = [bool]$cfg.colSafe
    $gapPct = [double]$cfg.colGap / 100
    $varPct = [double]$cfg.colVar / 100
    # the star word is a very short one (I, A, OH) or else the longest
    $star = 0; $best = -1
    for ($i = 0; $i -lt $count; $i++) {
        $len = $words[$i].Length
        $score = if ($len -le 2) { 100 - $len } else { $len }
        if ($score -gt $best) { $best = $score; $star = $i }
    }
    $big = if ($spec.ContainsKey('big')) { [double]$spec['big'] } else { 2.4 }
    $big = 1 + ($big - 1) * $varPct
    $tilt = if ($spec.ContainsKey('tilt')) { [double]$spec['tilt'] } else { 0.0 }
    if ($safe) { $tilt = [Math]::Min($tilt, 3.0) }
    $scales = @(for ($i = 0; $i -lt $count; $i++) {
        if ($i -eq $star -and $count -ge 3) { $big }
        elseif ($spec.ContainsKey('even')) { 1.0 }
        else { 1 + ((0.85, 1.0, 1.0, 1.3)[$rand.Next(4)] - 1) * $varPct }
    })
    # direction: h = all words lie flat, mix = a few words stand upright in a column beside the rows, v = all words stand upright
    $dir = switch ([int]$cfg.colDir) { 1 { 'h' } 2 { 'mix' } 3 { 'v' } default { if ($spec.ContainsKey('dir')) { [string]$spec['dir'] } else { 'h' } } }
    $upright = @{}
    if ($dir -eq 'v') { for ($i = 0; $i -lt $count; $i++) { $upright[$i] = $true } }
    elseif ($dir -eq 'mix' -and $count -ge 2) {
        $want = if ($spec.ContainsKey('vcount')) { [int]$spec['vcount'] } elseif ($count -ge 6) { 2 } else { 1 }
        $want = [Math]::Min($want, [Math]::Max(1, $count - 1))
        $cand = @(0..($count - 1) | Sort-Object { $rand.Next() })
        if ($count -ge 3 -and $words[$star].Length -ge 3 -and $rand.Next(2) -eq 0) { $cand = @($star) + @($cand | Where-Object { $_ -ne $star }) }
        foreach ($i in $cand) { if ($upright.Count -ge $want) { break }; $upright[$i] = $true }
    }
    $vIds = @(0..($count - 1) | Where-Object { $upright.ContainsKey($_) })
    $hIds = @(0..($count - 1) | Where-Object { -not $upright.ContainsKey($_) })
    $alignKey = switch ([int]$cfg.colAlign) { 1 { 'center' } 2 { 'start' } 3 { 'end' } 4 { 'mix' } default { if ($spec.ContainsKey('align')) { [string]$spec['align'] } else { 'center' } } }
    $typeface = New-Object System.Windows.Media.Typeface($main.FontFamily, $main.FontStyle, $main.FontWeight, [System.Windows.FontStretches]::Normal)
    $culture = [System.Globalization.CultureInfo]::CurrentUICulture

    # shrink everything until all the words fit inside the area (with "no overlap" every word also gets room for its shadow)
    $base = [double]$cfg.size * 1.1 * [double]$cfg.colSize / 100
    for ($try = 0; $try -lt 14; $try++) {
        $sizes = @(); $widths = @(); $heights = @(); $pads = @(); $fulls = @()
        for ($i = 0; $i -lt $count; $i++) {
            $size = $base * $scales[$i]
            $measure = New-Object System.Windows.Media.FormattedText($words[$i], $culture, [System.Windows.FlowDirection]::LeftToRight, $typeface, $size, [System.Windows.Media.Brushes]::White)
            $pad = if ($safe) { [Math]::Max([double]3, $size * 0.07) * 2.2 } else { 0.0 }
            $sizes += $size; $pads += $pad; $fulls += $measure.Height
            $widths += $measure.Width + $pad; $heights += $measure.Height * 0.85 + $pad
        }
        $gap = $base * 0.25 * $gapPct
        if ($safe) { $gap = [Math]::Max($gap, $base * 0.1) }
        $lineGap = if ($safe) { $gap * 0.6 } else { $gap * 0.3 }
        $packV = Pack-Lines $widths $heights $vIds $areaH $gap $lineGap
        $stripW = if ($vIds.Count -gt 0) { $packV.extent } else { 0.0 }
        $hAvail = if ($vIds.Count -gt 0 -and $hIds.Count -gt 0) { $areaW - $stripW - $gap * 1.5 } else { $areaW }
        $packH = Pack-Lines $widths $heights $hIds ([Math]::Max([double]1, $hAvail)) $gap $lineGap
        $stripLimit = if ($hIds.Count -gt 0) { $areaW * 0.55 } else { $areaW }
        if (-not $packH.tooLong -and -not $packV.tooLong -and $packH.extent -le $areaH -and $stripW -le $stripLimit) { break }
        $base *= 0.85
    }

    # upright words go into a strip on one side, flat words into rows on the rest of the area
    $pos = @{}
    $left = ($rand.Next(2) -eq 0)
    if ($spec.ContainsKey('vside')) { $left = ([string]$spec['vside'] -eq 'l') }
    if ($vIds.Count -gt 0) {
        $stripX = if ($hIds.Count -gt 0 -and -not $left) { $areaW - $stripW } else { 0.0 }
        $stripBox = if ($hIds.Count -gt 0) { $stripW } else { $areaW }
        Place-Lines $packV $widths $heights $true $stripX 0.0 $stripBox $areaH $gap $lineGap $alignKey $pos
    }
    if ($hIds.Count -gt 0) {
        $rowsX = if ($vIds.Count -gt 0 -and $left) { $stripW + $gap * 1.5 } else { 0.0 }
        Place-Lines $packH $widths $heights $false $rowsX 0.0 $hAvail $areaH $gap $lineGap $alignKey $pos
    }

    $comic = if ($spec.ContainsKey('comic')) { [string]$spec['comic'] } else { '' }
    if ($comic) {
        # all shapes are added first, so every word stays in front of them
        $colors = '#FFFFD426', '#FFFF4D6D', '#FF22C7F2', '#FF8BE04E', '#FFFF8A2A'
        $dots = New-DotBrush
        if ($comic -eq 'rame') { Add-ComicCrowd $areaW $areaH }
        for ($i = 0; $i -lt $count; $i++) {
            $isStar = $i -eq $star
            # every word in bubble style, otherwise the star word and every third word
            if (-not ($isStar -or $comic -in 'balon', 'rame' -or ($i % 3) -eq 0)) { continue }
            $w = $widths[$i]; $h = $heights[$i]
            if ($upright.ContainsKey($i)) { $w = $heights[$i]; $h = $widths[$i] }
            $kind = if ($comic -eq 'campur') { if ($isStar) { 'ledakan' } else { 'panel' } } else { $comic }
            if ($comic -eq 'rame') { $kind = if ($isStar) { 'ledakan' } elseif ($i % 2) { 'balon' } else { 'panel' } }
            $color = if ($comic -eq 'balon') { ('#FFFFFFFF', '#FFFFE14D', '#FF9BE7FF')[$i % 3] } else { $colors[$i % $colors.Count] }
            Add-ComicBackdrop $kind ($pos[$i].x + $w / 2) ($pos[$i].y + $h / 2) $w $h ([int]($i * 120 / $speed)) $color
            Add-ComicDots $dots
        }
        Add-ComicSparks $areaW $areaH
    }

    $fx = $fxBrush.Color
    $light = [System.Windows.Media.Color]::FromRgb([byte](($fx.R + 255) / 2), [byte](($fx.G + 255) / 2), [byte](($fx.B + 255) / 2))
    $lightBrush = New-Object System.Windows.Media.SolidColorBrush($light)
    for ($i = 0; $i -lt $count; $i++) {
        $size = $sizes[$i]
        $isUp = $upright.ContainsKey($i)
        $depth = [Math]::Max([double]3, $size * 0.07)
        $extra = $fulls[$i] * 0.15
        $twoTone = $spec.ContainsKey('twotone') -and ($i % 2 -eq 1)
        $cell = New-Object System.Windows.Controls.Grid
        $cell.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
        # deep, light shadow layer and the letters with a solid shadow in the effect colour
        $deep = New-Object System.Windows.Controls.TextBlock
        $front = New-Object System.Windows.Controls.TextBlock
        foreach ($block in $deep, $front) {
            $block.Text = $words[$i]
            $block.FontFamily = $main.FontFamily; $block.FontSize = $size
            $block.FontStyle = $main.FontStyle; $block.FontWeight = $main.FontWeight
        }
        $deep.Foreground = if ($twoTone) { $fxBrush } else { $lightBrush }
        $deep.RenderTransform = New-Object System.Windows.Media.TranslateTransform((-2 * $depth), (2 * $depth))
        $front.Foreground = if ($twoTone) { $lightBrush } else { $fillBrush }
        $shadow = New-Object System.Windows.Media.Effects.DropShadowEffect
        $shadow.RenderingBias = 'Performance'
        $shadow.Color = if ($twoTone) { $fillBrush.Color } else { $fx }
        $shadow.BlurRadius = 0; $shadow.ShadowDepth = $depth; $shadow.Direction = 225; $shadow.Opacity = 1
        $front.Effect = $shadow
        [void]$cell.Children.Add($deep); [void]$cell.Children.Add($front)
        if ($comic) { $deep.Opacity = 0; $front.Effect = $null; Add-ComicText $cell $front $size }
        if ($isUp) {
            $cell.LayoutTransform = New-Object System.Windows.Media.RotateTransform(-90)
            [System.Windows.Controls.Canvas]::SetLeft($cell, $pos[$i].x - $extra / 2)
            [System.Windows.Controls.Canvas]::SetTop($cell, $pos[$i].y)
        } else {
            [System.Windows.Controls.Canvas]::SetLeft($cell, $pos[$i].x + $pads[$i])
            [System.Windows.Controls.Canvas]::SetTop($cell, $pos[$i].y - $extra / 2)
        }

        $scale = New-Object System.Windows.Media.ScaleTransform(0, 0)
        $turn = New-Object System.Windows.Media.RotateTransform(0)
        $shift = New-Object System.Windows.Media.TranslateTransform
        $chain = New-Object System.Windows.Media.TransformGroup
        foreach ($part in $scale, $turn, $shift) { $chain.Children.Add($part) }
        $cell.RenderTransform = $chain
        $cell.Opacity = 0
        [void]$collage.Children.Add($cell)

        # pop in one after another (in reading order): grow past full size, swing into place, slide in
        $delay = [int]($i * 120 / $speed)
        $side = if ($i % 2) { -1 } else { 1 }
        $peak = if ($safe) { if ($i -eq $star -and $count -ge 3) { 1.12 } else { 1.06 } } else { if ($i -eq $star -and $count -ge 3) { 1.35 } else { 1.15 } }
        $rest = ($rand.NextDouble() * 2 - 1) * $tilt
        if ($spec.ContainsKey('enter')) {
            $way = $rand.Next(4)
            $fromX = (-170, 170, 0, 0)[$way]; $fromY = (0, 0, -110, 110)[$way]
        } else {
            $fromX = $side * (40 + $rand.Next(50)); $fromY = (-1) * $side * 24
        }
        $fade = New-Anim 0 1 90
        $fade.BeginTime = [TimeSpan]::FromMilliseconds($delay)
        $cell.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
        $scale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-PopFrames 0 $peak ([int](520 / $speed)) $delay))
        $scale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-PopFrames 0 $peak ([int](520 / $speed)) $delay))
        $swing = New-Anim ($rest + $side * 14) $rest ([int](560 / $speed)) (Get-Ease 'back')
        $slideX = New-Anim $fromX 0 ([int](560 / $speed)) (Get-Ease 'back')
        $slideY = New-Anim $fromY 0 ([int](560 / $speed)) (Get-Ease 'back')
        foreach ($item in $swing, $slideX, $slideY) { $item.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
        $turn.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $swing)
        $shift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $slideX)
        $shift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $slideY)
    }
}
# ---------- Instagram: the lyric is typed into a comment box, posted, then flies into the profile note ----------
# flow: both = comment box then note / comment = only the comment / note = only the note bubble above the profile picture
# theme: dark / light
$script:igK = 1.0
$script:igEaseIO = New-Object System.Windows.Media.Animation.CubicEase -Property @{ EasingMode = 'EaseInOut' }
# every time of the sequence is written for speed 100% and a 4 second line; this turns it into real milliseconds
function Get-IgT([double]$v) { [int][Math]::Max(0, [Math]::Round($v * $script:igK)) }
function New-IgText([string]$text, [double]$size, [string]$color, [bool]$bold = $false) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text
    $t.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
    $t.FontSize = $size
    $t.Foreground = New-ComicBrush $color
    if ($bold) { $t.FontWeight = [System.Windows.FontWeights]::SemiBold }
    $t
}
function New-IgShadow([double]$blur, [double]$depth, [double]$opacity) {
    New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{ RenderingBias = 'Performance'; BlurRadius = $blur; ShadowDepth = $depth; Opacity = $opacity; Color = [System.Windows.Media.Colors]::Black }
}
# round profile picture: the album cover when there is one
function New-IgAvatar([double]$size, $look = $null) {
    $e = New-Object System.Windows.Shapes.Ellipse
    $e.Width = $size; $e.Height = $size
    if ($look -and $look.file) {
        $bitmap = Load-PicFile ([string]$look.file)
        if ($bitmap) {
            $fill = New-Object System.Windows.Media.ImageBrush($bitmap)
            $fill.Stretch = 'UniformToFill'
            $e.Fill = $fill
        } else { $look = @{ c1 = '#FFFF5FA2'; c2 = '#FF7C5CFF' } }
    }
    if ($look -and $look.c1) {
        $e.Fill = New-Object System.Windows.Media.LinearGradientBrush((ConvertTo-Color ([string]$look.c1)), (ConvertTo-Color ([string]$look.c2)), 45)
    } elseif ($e.Fill) {
    } elseif ($script:artImage) {
        $fill = New-Object System.Windows.Media.ImageBrush($script:artImage)
        $fill.Stretch = 'UniformToFill'
        $e.Fill = $fill
    } else { $e.Fill = $picPlaceholder }
    $e
}
# an element with its own scale + move, so every animation has a property of its own
function New-IgXf($element, [double]$ox = 0.5, [double]$oy = 0.5) {
    $scale = New-Object System.Windows.Media.ScaleTransform(1, 1)
    $move = New-Object System.Windows.Media.TranslateTransform(0, 0)
    $group = New-Object System.Windows.Media.TransformGroup
    [void]$group.Children.Add($scale)
    [void]$group.Children.Add($move)
    $element.RenderTransformOrigin = New-Object System.Windows.Point($ox, $oy)
    $element.RenderTransform = $group
    @{ scale = $scale; move = $move }
}
# one value animation that waits for $delay (the start value is set at once, so nothing flashes before it begins)
function Start-IgAnim($target, $property, [double]$from, [double]$to, [int]$ms, $ease, [int]$delay) {
    $target.SetValue($property, $from)
    $a = New-Anim $from $to ([Math]::Max(1, $ms)) $ease
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    $target.BeginAnimation($property, $a)
}
function Start-IgScale($xf, [double]$from, [double]$to, [int]$ms, $ease, [int]$delay) {
    Start-IgAnim $xf.scale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) $from $to $ms $ease $delay
    Start-IgAnim $xf.scale ([System.Windows.Media.ScaleTransform]::ScaleYProperty) $from $to $ms $ease $delay
}
# value changes at exact moments (times in ms from the start of this animation); linear = smooth, otherwise instant
function Start-IgKeys($target, $property, $values, $times, [bool]$linear, [int]$delay) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    for ($i = 0; $i -lt $values.Count; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($times[$i]))
        $frame = if ($linear) { New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame([double]$values[$i], $time) }
                 else { New-Object System.Windows.Media.Animation.DiscreteDoubleKeyFrame([double]$values[$i], $time) }
        [void]$a.KeyFrames.Add($frame)
    }
    $target.SetValue($property, [double]$values[0])
    $target.BeginAnimation($property, $a)
}
# the text appears letter by letter; $clearAt (ms) empties it again (the comment was sent)
function Start-IgTyping($textBlock, [string]$clean, [int]$typeMs, [int]$delay, [int]$maxVisible, [bool]$cursor, [int]$clearAt) {
    $a = New-Object System.Windows.Media.Animation.StringAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    $count = $clean.Length
    $caret = if ($cursor) { '|' } else { '' }
    $first = New-Object System.Windows.Media.Animation.DiscreteStringKeyFrame($caret, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::Zero))
    [void]$a.KeyFrames.Add($first)
    $last = 0
    for ($n = 1; $n -le $count; $n++) {
        $shown = $clean.Substring(0, $n)
        if ($maxVisible -gt 0 -and $shown.Length -gt $maxVisible) { $shown = ([string][char]0x2026) + $shown.Substring($shown.Length - ($maxVisible - 1)) }
        $at = [Math]::Max($last, [int][Math]::Round($typeMs * $n / $count))
        $last = $at
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($at))
        [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteStringKeyFrame(($shown + $caret), $time)))
    }
    if ($clearAt -gt 0 -or ($script:sceneStatic -and $maxVisible -gt 0)) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds([Math]::Max($last + 1, $clearAt)))
        [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteStringKeyFrame('', $time)))
    } elseif ($cursor) {
        # typed in full: the cursor goes away
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($last + 120))
        [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteStringKeyFrame($clean, $time)))
    }
    $textBlock.Text = $caret
    $textBlock.BeginAnimation([System.Windows.Controls.TextBlock]::TextProperty, $a)
}

# one comment of the list; liked = red heart
# a made-up commenter: a user name and a profile picture (a file of the "images" folder, or a random colour gradient)
$script:igNames = 'dewi', 'rizky', 'putri', 'andi', 'nadia', 'bagas', 'sinta', 'fajar', 'laras', 'dimas', 'citra', 'raka', 'salsa', 'yoga', 'mira', 'tegar', 'ayu', 'reza', 'intan', 'galih', 'nova', 'kevin', 'dinda', 'arya'
$script:igTails = 'official', 'gram', 'story', 'vibes', 'id', 'xx', 'real', 'daily', 'mood', 'lyrics', 'music', 'aja'
function New-IgIdentity {
    $name = [string]$script:igNames[$rand.Next($script:igNames.Count)]
    switch ($rand.Next(5)) {
        0 { $name += '_' + [string]$script:igTails[$rand.Next($script:igTails.Count)] }
        1 { $name += '.' + [string]$script:igNames[$rand.Next($script:igNames.Count)] }
        2 { $name += [string]$rand.Next(1, 100) }
        3 { $name += '_' + [string]$rand.Next(10, 100) }
        default { $name += [string]$script:igTails[$rand.Next($script:igTails.Count)] }
    }
    $look = $null
    $files = @(Get-PicFiles)
    if ($files.Count -gt 0 -and $rand.Next(3) -gt 0) { $look = @{ file = [string]$files[$rand.Next($files.Count)] } }
    else {
        $h = $rand.NextDouble() * 360
        $a = [Native]::HsvToRgb($h, 0.65, 0.95); $b = [Native]::HsvToRgb(($h + 40 + $rand.Next(60)) % 360, 0.8, 0.75)
        $look = @{ c1 = ('#FF{0:X2}{1:X2}{2:X2}' -f $a[0], $a[1], $a[2]); c2 = ('#FF{0:X2}{1:X2}{2:X2}' -f $b[0], $b[1], $b[2]) }
    }
    @{ user = $name; look = $look }
}
function New-IgCommentRow([string]$user, [string]$text, $col, [bool]$liked, $look = $null) {
    $row = New-Object System.Windows.Controls.Grid
    $row.Margin = New-Object System.Windows.Thickness(0, 2, 0, 16)
    foreach ($w in 'Auto', '*', 'Auto') {
        $def = New-Object System.Windows.Controls.ColumnDefinition
        $def.Width = if ($w -eq '*') { New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::Auto }
        [void]$row.ColumnDefinitions.Add($def)
    }
    $pic = New-IgAvatar 42 $look
    $pic.VerticalAlignment = 'Top'
    [System.Windows.Controls.Grid]::SetColumn($pic, 0)
    $body = New-Object System.Windows.Controls.StackPanel
    $body.Margin = New-Object System.Windows.Thickness(12, 0, 8, 0)
    $who = New-Object System.Windows.Controls.TextBlock
    $who.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
    $nameRun = New-Object System.Windows.Documents.Run($user)
    $nameRun.FontSize = 15; $nameRun.FontWeight = [System.Windows.FontWeights]::SemiBold; $nameRun.Foreground = New-ComicBrush $col.text
    $ageRun = New-Object System.Windows.Documents.Run('   Baru saja')
    $ageRun.FontSize = 13; $ageRun.Foreground = New-ComicBrush $col.dim
    [void]$who.Inlines.Add($nameRun); [void]$who.Inlines.Add($ageRun)
    $said = New-IgText $text 21 $col.text
    $said.TextWrapping = 'Wrap'; $said.MaxWidth = 440; $said.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
    $reply = New-IgText 'Balas' 13 $col.dim $true
    $reply.Margin = New-Object System.Windows.Thickness(0, 5, 0, 0)
    [void]$body.Children.Add($who); [void]$body.Children.Add($said); [void]$body.Children.Add($reply)
    [System.Windows.Controls.Grid]::SetColumn($body, 1)
    $heartBox = New-Object System.Windows.Controls.Grid
    $heartBox.Width = 30; $heartBox.Height = 30; $heartBox.VerticalAlignment = 'Top'; $heartBox.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
    $heartShape = [System.Windows.Media.Geometry]::Parse('M12,21 C5,15 1,11 1,7 C1,4 3,2 6,2 C8.5,2 10.5,3.3 12,5.5 C13.5,3.3 15.5,2 18,2 C21,2 23,4 23,7 C23,11 19,15 12,21 Z')
    $heartLine = New-Object System.Windows.Shapes.Path -Property @{ Data = $heartShape; Stretch = 'Uniform'; Width = 22; Height = 22; Stroke = (New-ComicBrush $col.dim); StrokeThickness = 1.6 }
    $heartFill = New-Object System.Windows.Shapes.Path -Property @{ Data = $heartShape; Stretch = 'Uniform'; Width = 22; Height = 22; Fill = (New-ComicBrush '#FFFF3040') }
    $heartXf = New-IgXf $heartFill
    if (-not $liked) { $heartXf.scale.ScaleX = 0; $heartXf.scale.ScaleY = 0 }
    [void]$heartBox.Children.Add($heartLine); [void]$heartBox.Children.Add($heartFill)
    [System.Windows.Controls.Grid]::SetColumn($heartBox, 2)
    [void]$row.Children.Add($pic); [void]$row.Children.Add($body); [void]$row.Children.Add($heartBox)
    @{ row = $row; heart = $heartXf }
}

# the comments stay: every lyric line becomes a new comment under the older ones (the list is cleared when the song changes)
function Build-Instagram([string]$text, $spec) {
    $collage.Children.Clear()
    $clean = ($text -replace '\s+', ' ').Trim()
    if (-not $clean) { return }
    $flow = if ($spec.ContainsKey('flow')) { [string]$spec['flow'] } else { 'both' }
    $light = ([string]$spec['theme'] -eq 'light')
    $areaW = [Math]::Max([double]100, $window.Width - 60)
    $areaH = [Math]::Max([double]80, $window.Height - 100)
    $collage.Width = $areaW; $collage.Height = $areaH

    $col = if ($light) {
        @{ sheet = '#FFFFFFFF'; line = '#FFDBDBDB'; box = '#FFEFEFEF'; boxLine = '#FFDBDBDB'; text = '#FF262626'; dim = '#FF8E8E8E'; bubble = '#FFFFFFFF'; gap = '#FFFFFFFF' }
    } else {
        @{ sheet = '#F21C1C1C'; line = '#FF363636'; box = '#FF262626'; boxLine = '#FF3C3C3C'; text = '#FFFFFFFF'; dim = '#FFA8A8A8'; bubble = '#FF262626'; gap = '#FF121212' }
    }
    # the user name is the artist, written like an Instagram handle
    $artist = [string]$cardUi.Artist.Text
    $user = ''
    if ($artist -and $artist -ne 'Putar lagu dulu') { $user = (($artist -split ',|&|;')[0]).ToLower() -replace '[^a-z0-9._]', '' }
    if (-not $user) { $user = 'lyric.overlay' }

    # who writes the comment: the artist, or (random versions) a made-up person with a random picture
    $who = if ($spec.ContainsKey('random')) { New-IgIdentity } else { @{ user = $user; look = $null } }

    # older comments of this song (the same line shown again, e.g. by a preview, replaces itself)
    $hist = $script:igHistory
    if ($hist.Count -gt 0 -and [string]$hist[$hist.Count - 1].text -ceq $clean) { $hist.RemoveAt($hist.Count - 1) }
    $older = @($hist | Select-Object -Last 10)
    if ($clean -ne ([string][char]0x266A)) {
        [void]$hist.Add(@{ user = $who.user; text = $clean; look = $who.look })
        while ($hist.Count -gt 30) { $hist.RemoveAt(0) }
    }
    $listH = [Math]::Max(60, [Math]::Min(900, [double]$cfg.igHeight))

    # ----- timing (ms, for speed 100% and a line of 4 seconds) -----
    $len = $clean.Length
    $typeMs = [Math]::Max(600, [Math]::Min(2000, $len * 38))
    $tType0 = 300
    $tPress = $tType0 + $typeMs + 150
    $tClear = $tPress + 110
    $tShow = $tClear + 20
    $tHeart = $tShow + 450
    $tFly = $tShow + 1000
    $flyMs = 700
    $total = switch ($flow) { 'comment' { $tHeart + 700 } 'note' { $tType0 + $typeMs + 600 } default { $tFly + $flyMs + 500 } }
    # a short line gets a faster show, so it is finished before the next lyric comes
    $secs = if ($script:lineSecs -gt 0) { [double]$script:lineSecs } else { 4.0 }
    $fit = [Math]::Max(0.45, [Math]::Min(1.0, ($secs * 800) / $total))
    $script:igK = $fit / ([Math]::Max(0.3, [double]$cfg.speed / 100))
    if ($script:sceneStatic) { $script:igK = 0.001 }
    $easeBack = Get-Ease 'back'

    # ----- note: bubble above the profile picture -----
    $scene = New-Object System.Windows.Controls.Grid
    $scene.HorizontalAlignment = 'Center'; $scene.VerticalAlignment = 'Center'
    $noteSize = if ($len -le 24) { 30 } elseif ($len -le 44) { 25 } else { 21 }
    $showNote = ($flow -ne 'comment')
    $showSheet = ($flow -ne 'note')
    $bubbleXf = $null; $noteXf = $null; $sheetXf = $null
    $bubble = $null; $noteText = $null; $ghost = $null; $noteZone = $null; $sheet = $null
    [void]$scene.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = [System.Windows.GridLength]::Auto }))
    if ($showNote -and $showSheet) { [void]$scene.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = [System.Windows.GridLength]::Auto })) }

    if ($showNote) {
        $noteZone = New-Object System.Windows.Controls.StackPanel
        $noteZone.Width = 290
        $noteZone.VerticalAlignment = 'Center'
        $noteXf = New-IgXf $noteZone
        $bubbleHost = New-Object System.Windows.Controls.StackPanel
        $bubbleHost.HorizontalAlignment = 'Center'
        $bubbleXf = New-IgXf $bubbleHost 0.5 1.0
        $bubble = New-Object System.Windows.Controls.Border
        $bubble.CornerRadius = New-Object System.Windows.CornerRadius(26)
        $bubble.Background = New-ComicBrush $col.bubble
        $bubble.Padding = New-Object System.Windows.Thickness(20, 12, 20, 12)
        $bubble.HorizontalAlignment = 'Center'
        $bubble.Effect = New-IgShadow 18 3 0.45
        $bubbleInner = New-Object System.Windows.Controls.Grid
        $sizer = New-IgText $clean $noteSize $col.text
        $sizer.Opacity = 0; $sizer.TextWrapping = 'Wrap'; $sizer.TextAlignment = 'Center'; $sizer.MaxWidth = 230
        $noteText = New-IgText '' $noteSize $col.text
        $noteText.TextWrapping = 'Wrap'; $noteText.TextAlignment = 'Center'; $noteText.MaxWidth = 230; $noteText.VerticalAlignment = 'Center'
        $ghost = New-IgText ('Catatan' + [char]0x2026) 22 $col.dim
        $ghost.HorizontalAlignment = 'Center'; $ghost.VerticalAlignment = 'Center'
        [void]$bubbleInner.Children.Add($sizer); [void]$bubbleInner.Children.Add($noteText); [void]$bubbleInner.Children.Add($ghost)
        $bubble.Child = $bubbleInner
        $tail = New-Object System.Windows.Controls.Canvas
        $tail.Width = 120; $tail.Height = 28; $tail.HorizontalAlignment = 'Center'
        $dot1 = New-Object System.Windows.Shapes.Ellipse -Property @{ Width = 16; Height = 16; Fill = (New-ComicBrush $col.bubble) }
        $dot2 = New-Object System.Windows.Shapes.Ellipse -Property @{ Width = 9; Height = 9; Fill = (New-ComicBrush $col.bubble) }
        [System.Windows.Controls.Canvas]::SetLeft($dot1, 32); [System.Windows.Controls.Canvas]::SetTop($dot1, 1)
        [System.Windows.Controls.Canvas]::SetLeft($dot2, 22); [System.Windows.Controls.Canvas]::SetTop($dot2, 16)
        [void]$tail.Children.Add($dot1); [void]$tail.Children.Add($dot2)
        [void]$bubbleHost.Children.Add($bubble); [void]$bubbleHost.Children.Add($tail)

        # profile picture with the story ring
        $avatarBox = New-Object System.Windows.Controls.Grid
        $avatarBox.Width = 112; $avatarBox.Height = 112; $avatarBox.HorizontalAlignment = 'Center'
        $gapDisc = New-Object System.Windows.Shapes.Ellipse -Property @{ Width = 106; Height = 106; Fill = (New-ComicBrush $col.gap) }
        $photo = New-IgAvatar 92
        $ring = New-Object System.Windows.Shapes.Ellipse
        $ring.Width = 108; $ring.Height = 108; $ring.StrokeThickness = 4
        $ringBrush = New-Object System.Windows.Media.LinearGradientBrush
        $ringBrush.StartPoint = New-Object System.Windows.Point(0, 1); $ringBrush.EndPoint = New-Object System.Windows.Point(1, 0)
        $stops = @(@('#FFFEDA75', 0.0), @('#FFFA7E1E', 0.25), @('#FFD62976', 0.5), @('#FF962FBF', 0.75), @('#FF4F5BD5', 1.0))
        foreach ($s in $stops) {
            $stop = New-Object System.Windows.Media.GradientStop
            $stop.Color = ConvertTo-Color ([string]$s[0]); $stop.Offset = [double]$s[1]
            [void]$ringBrush.GradientStops.Add($stop)
        }
        $ring.Stroke = $ringBrush
        [void]$avatarBox.Children.Add($gapDisc); [void]$avatarBox.Children.Add($photo); [void]$avatarBox.Children.Add($ring)
        $label = New-IgText 'Catatanmu' 15 $col.dim
        $label.HorizontalAlignment = 'Center'; $label.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
        [void]$noteZone.Children.Add($bubbleHost); [void]$noteZone.Children.Add($avatarBox); [void]$noteZone.Children.Add($label)
        [System.Windows.Controls.Grid]::SetColumn($noteZone, 0)
        [void]$scene.Children.Add($noteZone)
        # the bubble waits empty and dim until the note arrives
        $bubble.Opacity = 0.6
    }

    # ----- comment sheet -----
    $commentWrap = $null; $commentXf = $null; $row = $null; $newRow = $null; $oldXf = $null
    $postXf = $null; $typed = $null; $placeholder = $null; $post = $null
    if ($showSheet) {
        $sheet = New-Object System.Windows.Controls.Border
        $sheet.Width = 620; $sheet.VerticalAlignment = 'Center'
        $sheet.CornerRadius = New-Object System.Windows.CornerRadius(26)
        $sheet.Background = New-ComicBrush $col.sheet
        $sheet.BorderBrush = New-ComicBrush $col.line
        $sheet.BorderThickness = New-Object System.Windows.Thickness(1)
        $sheet.Padding = New-Object System.Windows.Thickness(18, 12, 18, 16)
        $sheet.Effect = New-IgShadow 22 4 0.5
        if ($showNote) { $sheet.Margin = New-Object System.Windows.Thickness(32, 0, 0, 0) }
        $sheetXf = New-IgXf $sheet
        $stack = New-Object System.Windows.Controls.StackPanel
        $grip = New-Object System.Windows.Controls.Border -Property @{ Width = 44; Height = 5; HorizontalAlignment = 'Center'; Opacity = 0.5; Background = (New-ComicBrush $col.dim) }
        $grip.CornerRadius = New-Object System.Windows.CornerRadius(3); $grip.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
        $head = New-IgText 'Komentar' 16 $col.text $true
        $head.HorizontalAlignment = 'Center'; $head.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12)

        # the list: older comments on top, the new one at the bottom; what does not fit is cut off at the top (faded)
        $listHost = New-Object System.Windows.Controls.Border
        $listHost.Height = $listH; $listHost.ClipToBounds = $true
        $fade = New-Object System.Windows.Media.LinearGradientBrush
        $fade.StartPoint = New-Object System.Windows.Point(0, 0); $fade.EndPoint = New-Object System.Windows.Point(0, 1)
        $fs1 = New-Object System.Windows.Media.GradientStop; $fs1.Color = ConvertTo-Color '#00000000'; $fs1.Offset = 0.0
        $fs2 = New-Object System.Windows.Media.GradientStop; $fs2.Color = ConvertTo-Color '#FF000000'; $fs2.Offset = 0.22
        $fs3 = New-Object System.Windows.Media.GradientStop; $fs3.Color = ConvertTo-Color '#FF000000'; $fs3.Offset = 1.0
        [void]$fade.GradientStops.Add($fs1); [void]$fade.GradientStops.Add($fs2); [void]$fade.GradientStops.Add($fs3)
        $listHost.OpacityMask = $fade
        $list = New-Object System.Windows.Controls.StackPanel
        $list.VerticalAlignment = 'Bottom'
        $oldStack = New-Object System.Windows.Controls.StackPanel
        $oldXf = New-IgXf $oldStack
        foreach ($item in $older) {
            $liked = (([string]$item.text).Length % 2 -eq 0)
            $made = New-IgCommentRow ([string]$item.user) ([string]$item.text) $col $liked $item.look
            [void]$oldStack.Children.Add($made.row)
        }
        # the new comment
        $newRow = New-IgCommentRow $who.user $clean $col $false $who.look
        $row = $newRow.row
        $heartXf = $newRow.heart
        $commentXf = New-IgXf $row
        $commentWrap = New-Object System.Windows.Controls.Border
        $commentWrap.Child = $row
        [void]$list.Children.Add($oldStack); [void]$list.Children.Add($commentWrap)
        $listHost.Child = $list

        # the comment box
        $box = New-Object System.Windows.Controls.Border
        $box.CornerRadius = New-Object System.Windows.CornerRadius(28)
        $box.Background = New-ComicBrush $col.box
        $box.BorderBrush = New-ComicBrush $col.boxLine
        $box.BorderThickness = New-Object System.Windows.Thickness(1)
        $box.Padding = New-Object System.Windows.Thickness(8, 7, 18, 7)
        $boxGrid = New-Object System.Windows.Controls.Grid
        foreach ($w in 'Auto', '*', 'Auto') {
            $def = New-Object System.Windows.Controls.ColumnDefinition
            $def.Width = if ($w -eq '*') { New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::Auto }
            [void]$boxGrid.ColumnDefinitions.Add($def)
        }
        $mini = New-IgAvatar 36
        [System.Windows.Controls.Grid]::SetColumn($mini, 0)
        $inputArea = New-Object System.Windows.Controls.Grid
        $inputArea.Margin = New-Object System.Windows.Thickness(12, 0, 8, 0); $inputArea.VerticalAlignment = 'Center'
        $placeholder = New-IgText ('Tambahkan komentar' + [char]0x2026) 19 $col.dim
        $typed = New-IgText '' 19 $col.text
        $typed.TextWrapping = 'NoWrap'
        [void]$inputArea.Children.Add($placeholder); [void]$inputArea.Children.Add($typed)
        [System.Windows.Controls.Grid]::SetColumn($inputArea, 1)
        $post = New-IgText 'Kirim' 17 '#FF0095F6' $true
        $post.VerticalAlignment = 'Center'
        $postXf = New-IgXf $post
        [System.Windows.Controls.Grid]::SetColumn($post, 2)
        [void]$boxGrid.Children.Add($mini); [void]$boxGrid.Children.Add($inputArea); [void]$boxGrid.Children.Add($post)
        $box.Child = $boxGrid

        [void]$stack.Children.Add($grip); [void]$stack.Children.Add($head); [void]$stack.Children.Add($listHost); [void]$stack.Children.Add($box)
        $sheet.Child = $stack
        [System.Windows.Controls.Grid]::SetColumn($sheet, $(if ($showNote) { 1 } else { 0 }))
        [void]$scene.Children.Add($sheet)
    }

    # overlay for the copy of the comment that flies to the note
    $flyer = $null; $flyXf = $null; $overlay = $null
    if ($flow -eq 'both') {
        $overlay = New-Object System.Windows.Controls.Canvas
        $overlay.IsHitTestVisible = $false
        [System.Windows.Controls.Grid]::SetColumnSpan($overlay, 2)
        $flyMade = New-IgCommentRow $who.user $clean $col $false $who.look
        $flyer = New-Object System.Windows.Controls.Border
        $flyer.Child = $flyMade.row
        $flyXf = New-IgXf $flyer
        $flyer.Opacity = 0
        [void]$overlay.Children.Add($flyer)
        [void]$scene.Children.Add($overlay)
    }

    # the scene follows the text size setting and the "ukuran" slider, and is shrunk to fit the lyric window
    $factor = [Math]::Max(0.3, [Math]::Min(3.0, ([double]$cfg.size / 46) * ([double]$cfg.igSize / 100)))
    $scene.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($factor, $factor)
    $vb = New-Object System.Windows.Controls.Viewbox
    $vb.Stretch = 'Uniform'; $vb.StretchDirection = 'DownOnly'
    $vb.Width = $areaW; $vb.Height = $areaH
    $vb.Child = $scene
    [void]$collage.Children.Add($vb)
    Register-Scene $vb $scene 'ig' $spec $(if ($flow -eq 'note') { Get-IgT ($tType0 + $typeMs) } else { Get-IgT $tShow }) ($older.Count -eq 0)

    # measured from the real layout: how far the old comments have to move up, and where the copy flies from and to
    $newH = 70.0; $dx = -470.0; $dy = -20.0; $flyX = 0.0; $flyY = 0.0; $flyW = 440.0
    if ($showSheet) {
        try {
            $vb.UpdateLayout()
            if ($commentWrap.ActualHeight -gt 0) { $newH = $commentWrap.ActualHeight }
            if ($flow -eq 'both' -and $commentWrap.ActualWidth -gt 0 -and $bubble.ActualWidth -gt 0) {
                $origin = $commentWrap.TranslatePoint((New-Object System.Windows.Point(0, 0)), $scene)
                $target = $bubble.TranslatePoint((New-Object System.Windows.Point(($bubble.ActualWidth / 2), ($bubble.ActualHeight / 2))), $scene)
                $flyX = $origin.X; $flyY = $origin.Y; $flyW = $commentWrap.ActualWidth
                $dx = $target.X - ($origin.X + $flyW / 2); $dy = $target.Y - ($origin.Y + $commentWrap.ActualHeight / 2)
                $flyer.Width = $flyW
            }
        } catch { Write-Log "instagram ukuran: $_" }
    }
    if ($flyer) { [System.Windows.Controls.Canvas]::SetLeft($flyer, $flyX); [System.Windows.Controls.Canvas]::SetTop($flyer, $flyY) }

    # ----- play -----
    $xProp = [System.Windows.Media.TranslateTransform]::XProperty
    $yProp = [System.Windows.Media.TranslateTransform]::YProperty
    $opProp = [System.Windows.UIElement]::OpacityProperty

    if ($showSheet) {
        # typing in the box; the "Kirim" button lights up while there is text
        Start-IgTyping $typed $clean (Get-IgT $typeMs) (Get-IgT $tType0) 36 $true ((Get-IgT ($tClear - $tType0)))
        Start-IgKeys $placeholder $opProp @(1, 0, 1) @(0, (Get-IgT $tType0), (Get-IgT $tClear)) $false 0
        Start-IgKeys $post $opProp @(0.4, 0.4, 1, 1, 0.4) @(0, (Get-IgT $tType0), (Get-IgT ($tType0 + 150)), (Get-IgT $tClear), (Get-IgT ($tClear + 120))) $true 0
        # pressing "Kirim"
        $pressTimes = @(0, (Get-IgT 100), (Get-IgT 220), (Get-IgT 320))
        Start-IgKeys $postXf.scale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) @(1, 0.78, 1.12, 1) $pressTimes $true (Get-IgT $tPress)
        Start-IgKeys $postXf.scale ([System.Windows.Media.ScaleTransform]::ScaleYProperty) @(1, 0.78, 1.12, 1) $pressTimes $true (Get-IgT $tPress)
        # the older comments move up by one place and the new comment appears at the bottom
        Start-IgAnim $oldXf.move $yProp $newH 0 (Get-IgT 480) $easeBack (Get-IgT $tShow)
        Start-IgAnim $row $opProp 0 1 (Get-IgT 240) $null (Get-IgT $tShow)
        Start-IgAnim $commentXf.move $yProp 70 0 (Get-IgT 480) $easeBack (Get-IgT $tShow)
        Start-IgScale $commentXf 0.92 1 (Get-IgT 400) $easeBack (Get-IgT $tShow)
        # the heart is tapped
        $heartXf.scale.ScaleX = 0; $heartXf.scale.ScaleY = 0
        foreach ($property in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
            $heartXf.scale.BeginAnimation($property, (New-PopFrames 0 1.45 (Get-IgT 420) (Get-IgT $tHeart)))
        }
    }

    if ($flow -eq 'both') {
        # a copy of the comment flies over to the note and the bubble pops open when it arrives
        $flyT = Get-IgT $tFly; $flyD = Get-IgT $flyMs
        Start-IgKeys $flyer $opProp @(0, 1, 1, 0) @(0, 1, (Get-IgT ($flyMs * 0.5)), $flyD) $true $flyT
        Start-IgAnim $flyXf.move $xProp 0 $dx $flyD $script:igEaseIO $flyT
        Start-IgAnim $flyXf.move $yProp 0 $dy $flyD $script:igEaseIO $flyT
        Start-IgScale $flyXf 1 0.5 $flyD $script:igEaseIO $flyT
        $popT = Get-IgT ($tFly + $flyMs * 0.55)
        Start-IgAnim $bubble $opProp 0.6 1 (Get-IgT 160) $null $popT
        foreach ($property in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
            $bubbleXf.scale.BeginAnimation($property, (New-PopFrames 0.55 1.16 (Get-IgT 520) $popT))
        }
        $noteText.Text = $clean
        Start-IgAnim $ghost $opProp 1 0 (Get-IgT 140) $null $popT
        Start-IgAnim $noteText $opProp 0 1 (Get-IgT 220) $null ($popT + (Get-IgT 70))
    } elseif ($flow -eq 'note') {
        # typed straight into the note
        Start-IgAnim $bubble $opProp 0.6 1 (Get-IgT 200) $null (Get-IgT $tType0)
        Start-IgAnim $ghost $opProp 1 0 (Get-IgT 120) $null (Get-IgT $tType0)
        Start-IgTyping $noteText $clean (Get-IgT $typeMs) (Get-IgT $tType0) 0 $true 0
        foreach ($property in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
            $bubbleXf.scale.BeginAnimation($property, (New-PopFrames 0.92 1.14 (Get-IgT 460) (Get-IgT ($tType0 + $typeMs + 80))))
        }
    }
}

# ---------- VS Code: every lyric line is typed as a line of code inside an editor window ----------
# vs = 1; lang = js / py / cpp / html / random (one language per song); theme = dark (default) / light
# the lines stay: every lyric becomes a new line under the older ones and the editor scrolls (cleared when the song changes)
$script:vsPal = @{
    dark = @{
        bg = '#FF1E1E1E'; title = '#FF3C3C3C'; titleText = '#FFCCCCCC'; act = '#FF333333'; actIcon = '#FF858585'; actOn = '#FFFFFFFF'
        tabs = '#FF252526'; tabOn = '#FF1E1E1E'; tabOff = '#FF2D2D2D'; tabText = '#FFFFFFFF'; tabDim = '#FF969696'; crumb = '#FFA9A9A9'
        gutter = '#FF858585'; gutterOn = '#FFC6C6C6'; cur = '#FF282828'; edge = '#FF454545'; status = '#FF007ACC'; statusText = '#FFFFFFFF'; caret = '#FFAEAFAD'
        def = '#FFD4D4D4'; str = '#FFCE9178'; func = '#FFDCDCAA'; var = '#FF9CDCFE'; var2 = '#FF4FC1FF'; type = '#FF4EC9B0'
        tag = '#FF569CD6'; punct = '#FF808080'; cmt = '#FF6A9955'; gold = '#FFFFD700'
    }
    light = @{
        bg = '#FFFFFFFF'; title = '#FFDDDDDD'; titleText = '#FF333333'; act = '#FF2C2C2C'; actIcon = '#FFA0A0A0'; actOn = '#FFFFFFFF'
        tabs = '#FFF3F3F3'; tabOn = '#FFFFFFFF'; tabOff = '#FFECECEC'; tabText = '#FF333333'; tabDim = '#FF6E6E6E'; crumb = '#FF6E6E6E'
        gutter = '#FF237893'; gutterOn = '#FF0B216F'; cur = '#FFF2F2F2'; edge = '#FFC8C8C8'; status = '#FF007ACC'; statusText = '#FFFFFFFF'; caret = '#FF000000'
        def = '#FF000000'; str = '#FFA31515'; func = '#FF795E26'; var = '#FF001080'; var2 = '#FF0070C1'; type = '#FF267F99'
        tag = '#FF800000'; punct = '#FF800000'; cmt = '#FF008000'; gold = '#FF0431FA'
    }
}
$script:vsTags = 'p', 'h1', 'h2', 'span', 'li', 'div', 'b', 'em'
$script:vsMetrics = $null
# the width of one letter of the monospaced code font (measured once)
function Get-VsMetrics([double]$size) {
    if ($script:vsMetrics -and $script:vsMetrics.size -eq $size) { return $script:vsMetrics }
    $face = New-Object System.Windows.Media.FontFamily('Consolas, Courier New')
    $typeface = New-Object System.Windows.Media.Typeface($face, [System.Windows.FontStyles]::Normal, [System.Windows.FontWeights]::Normal, [System.Windows.FontStretches]::Normal)
    $probe = New-Object System.Windows.Media.FormattedText(('M' * 40), [System.Globalization.CultureInfo]::InvariantCulture, [System.Windows.FlowDirection]::LeftToRight, $typeface, $size, [System.Windows.Media.Brushes]::White)
    $script:vsMetrics = @{ size = $size; face = $face; cw = ($probe.WidthIncludingTrailingWhitespace / 40) }
    $script:vsMetrics
}
# a lyric line as code: the whole text plus a colour kind for every letter; "typed" = how many letters the keyboard types
# (the closing part of the line is added by the editor itself, like auto-closing brackets)
function ConvertTo-VsCode([string]$clean, [string]$lang) {
    $quoted = $clean.Replace('\', '\\').Replace('"', '\"')
    $bodyKind = 'str'
    switch ($lang) {
        'py' {
            $head = @(@('print', 'func'), @('(', 'gold'), @('"', 'str')); $body = $quoted
            $tail = @(@('"', 'str'), @(')', 'gold'))
        }
        'cpp' {
            $head = @(@('std', 'type'), @('::', 'def'), @('cout', 'var'), @(' << ', 'def'), @('"', 'str')); $body = $quoted
            $tail = @(@('"', 'str'), @(' << ', 'def'), @('std', 'type'), @('::', 'def'), @('endl', 'var'), @(';', 'def'))
        }
        'html' {
            $tag = [string]$script:vsTags[$rand.Next($script:vsTags.Count)]
            $head = @(@('<', 'punct'), @($tag, 'tag'), @('>', 'punct'))
            $body = $clean.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;'); $bodyKind = 'def'
            $tail = @(@('</', 'punct'), @($tag, 'tag'), @('>', 'punct'))
        }
        default {
            $head = @(@('console', 'var2'), @('.', 'def'), @('log', 'func'), @('(', 'gold'), @('"', 'str')); $body = $quoted
            $tail = @(@('"', 'str'), @(')', 'gold'), @(';', 'def'))
        }
    }
    $sb = New-Object System.Text.StringBuilder
    $kinds = New-Object System.Collections.ArrayList
    foreach ($p in $head) {
        [void]$sb.Append([string]$p[0])
        for ($i = 0; $i -lt ([string]$p[0]).Length; $i++) { [void]$kinds.Add([string]$p[1]) }
    }
    $headLen = $sb.Length
    [void]$sb.Append($body)
    for ($i = 0; $i -lt $body.Length; $i++) { [void]$kinds.Add($bodyKind) }
    $typed = $sb.Length
    foreach ($p in $tail) {
        [void]$sb.Append([string]$p[0])
        for ($i = 0; $i -lt ([string]$p[0]).Length; $i++) { [void]$kinds.Add([string]$p[1]) }
    }
    @{ text = $sb.ToString(); kinds = @($kinds); typed = $typed; head = $headLen; src = $clean }
}
# a comment line (the song name on top of the file, and the instrumental break sign)
function ConvertTo-VsComment([string]$content, [string]$lang, [string]$src = '') {
    $text = switch ($lang) { 'py' { "# $content" } 'html' { "<!-- $content -->" } default { "// $content" } }
    $kinds = @(1..$text.Length | ForEach-Object { 'cmt' })
    @{ text = $text; kinds = $kinds; typed = $text.Length; head = 0; src = $src }
}
function New-VsGlyph([int]$code, [double]$size, [string]$color) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = [string][char]$code
    $t.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe MDL2 Assets')
    $t.FontSize = $size
    $t.Foreground = New-ComicBrush $color
    $t
}
function New-VsLabel([string]$text, [double]$size, [string]$color) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text
    $t.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
    $t.FontSize = $size
    $t.Foreground = New-ComicBrush $color
    $t.VerticalAlignment = 'Center'
    $t
}
function New-VsRowDef([double]$height) {
    $d = New-Object System.Windows.Controls.RowDefinition
    if ($height -gt 0) { $d.Height = New-Object System.Windows.GridLength($height) } else { $d.Height = [System.Windows.GridLength]::Auto }
    $d
}
function New-VsColDef([double]$width) {
    $d = New-Object System.Windows.Controls.ColumnDefinition
    if ($width -gt 0) { $d.Width = New-Object System.Windows.GridLength($width) } else { $d.Width = [System.Windows.GridLength]::Auto }
    $d
}
# letters from..to of a line as one text block, coloured by kind
function New-VsBlock($item, [int]$from, [int]$to, $c, $m, [double]$size, [double]$lineH) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.FontFamily = $m.face; $tb.FontSize = $size
    $tb.LineHeight = $lineH; $tb.LineStackingStrategy = 'BlockLineHeight'
    $tb.TextWrapping = 'NoWrap'
    $i = $from
    while ($i -lt $to) {
        $k = [string]$item.kinds[$i]
        $j = $i
        while ($j -lt $to -and [string]$item.kinds[$j] -eq $k) { $j++ }
        $run = New-Object System.Windows.Documents.Run($item.text.Substring($i, $j - $i))
        $run.Foreground = New-ComicBrush $c[$k]
        [void]$tb.Inlines.Add($run)
        $i = $j
    }
    $tb
}
# one line of the editor: line number + code. The line that is being typed also gets the pieces the animation moves.
function New-VsRow($item, [int]$num, [bool]$current, $c, $m, [double]$size, [double]$lineH, [double]$codeW) {
    $row = New-Object System.Windows.Controls.Border
    $row.Height = $lineH
    if ($current) { $row.Background = New-ComicBrush $c.cur }
    $grid = New-Object System.Windows.Controls.Grid
    [void]$grid.ColumnDefinitions.Add((New-VsColDef 62))
    [void]$grid.ColumnDefinitions.Add((New-VsColDef 0))
    $n = New-Object System.Windows.Controls.TextBlock
    $n.Text = [string]$num
    $n.FontFamily = $m.face; $n.FontSize = 16
    $n.TextAlignment = 'Right'; $n.VerticalAlignment = 'Center'
    $n.Margin = New-Object System.Windows.Thickness(0, 0, 22, 0)
    $n.Foreground = New-ComicBrush $(if ($current) { $c.gutterOn } else { $c.gutter })
    [System.Windows.Controls.Grid]::SetColumn($n, 0)
    $code = New-Object System.Windows.Controls.Canvas
    $code.Height = $lineH; $code.Width = $codeW
    [System.Windows.Controls.Grid]::SetColumn($code, 1)
    $len = ([string]$item.text).Length
    $result = @{ row = $row; a = $null; b = $null; caret = $null; caretXf = $null; bXf = $null; clip = $null }
    if (-not $current) {
        $whole = New-VsBlock $item 0 $len $c $m $size $lineH
        [void]$code.Children.Add($whole)
    } else {
        $typed = [int]$item.typed
        $a = New-VsBlock $item 0 $typed $c $m $size $lineH
        $clip = New-Object System.Windows.Media.RectangleGeometry
        $clip.Rect = New-Object System.Windows.Rect(0, 0, 0, $lineH)
        $a.Clip = $clip
        [void]$code.Children.Add($a)
        $b = $null; $bXf = $null
        if ($typed -lt $len) {
            $b = New-VsBlock $item $typed $len $c $m $size $lineH
            $b.Opacity = 0
            $bXf = New-Object System.Windows.Media.TranslateTransform(($typed * $m.cw), 0)
            $b.RenderTransform = $bXf
            [void]$code.Children.Add($b)
        }
        $caret = New-Object System.Windows.Shapes.Rectangle
        $caret.Width = 2; $caret.Height = 22
        $caret.Fill = New-ComicBrush $c.caret
        $caretXf = New-Object System.Windows.Media.TranslateTransform(0, 0)
        $caret.RenderTransform = $caretXf
        [System.Windows.Controls.Canvas]::SetTop($caret, ($lineH - 22) / 2)
        [void]$code.Children.Add($caret)
        $result.a = $a; $result.b = $b; $result.caret = $caret; $result.caretXf = $caretXf; $result.bXf = $bXf; $result.clip = $clip
    }
    [void]$grid.Children.Add($n); [void]$grid.Children.Add($code)
    $row.Child = $grid
    $result
}
# the part of the line that is typed so far is a clip that grows letter by letter
function Start-VsClip($clip, $widths, $times, [double]$h, [int]$delay) {
    $a = New-Object System.Windows.Media.Animation.RectAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    for ($i = 0; $i -lt $widths.Count; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($times[$i]))
        $rect = New-Object System.Windows.Rect(0, 0, [double]$widths[$i], $h)
        [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteRectKeyFrame($rect, $time)))
    }
    $clip.BeginAnimation([System.Windows.Media.RectangleGeometry]::RectProperty, $a)
}
# "Ln 4, Col 17" in the status bar follows the keyboard
function Start-VsStatus($textBlock, [int]$lineNo, [int]$keys, $times, [int]$delay) {
    $a = New-Object System.Windows.Media.Animation.StringAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    for ($n = 0; $n -le $keys; $n++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($times[$n]))
        [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteStringKeyFrame(("Ln {0}, Col {1}" -f $lineNo, ($n + 1)), $time)))
    }
    $textBlock.Text = "Ln $lineNo, Col 1"
    $textBlock.BeginAnimation([System.Windows.Controls.TextBlock]::TextProperty, $a)
}

function Build-VsCode([string]$text, $spec) {
    $collage.Children.Clear()
    $clean = ($text -replace '\s+', ' ').Trim()
    if (-not $clean) { return }
    $c = if ([string]$spec['theme'] -eq 'light') { $script:vsPal.light } else { $script:vsPal.dark }
    $areaW = [Math]::Max([double]100, $window.Width - 60)
    $areaH = [Math]::Max([double]80, $window.Height - 100)
    $collage.Width = $areaW; $collage.Height = $areaH

    # one language for the whole song (random = chosen at the start of the song)
    $want = [string]$spec['lang']
    if ($want -eq 'random') {
        if (-not $script:vsLang) { $script:vsLang = [string]$script:codeLangs[$rand.Next($script:codeLangs.Count)] }
        $lang = $script:vsLang
    } else { $lang = $want; $script:vsLang = $lang }
    $ext = @{ js = 'js'; py = 'py'; cpp = 'cpp'; html = 'html' }[$lang]
    $langName = @{ js = 'JavaScript'; py = 'Python'; cpp = 'C++'; html = 'HTML' }[$lang]
    $badge = @{ js = @('JS', '#FFE8D44D'); py = @('PY', '#FF4B8BBE'); cpp = @('C++', '#FF519ABA'); html = @('<>', '#FFE37933') }[$lang]

    # file name = song title
    $artist = ([string]$cardUi.Artist.Text -replace '\s+', ' ').Trim()
    $songTitle = ([string]$cardUi.Title.Text -replace '\s+', ' ').Trim()
    if ($artist -eq 'Putar lagu dulu') { $artist = '' }
    if ($songTitle -eq 'Belum ada musik') { $songTitle = '' }
    $file = ($songTitle.ToLower() -replace '[^a-z0-9]+', '_').Trim('_')
    if (-not $file) { $file = 'lyrics' }
    if ($file.Length -gt 20) { $file = $file.Substring(0, 20).Trim('_') }
    $file = "$file.$ext"

    # the file: first line = song name, then one line per lyric
    $hist = $script:vsHistory
    if ($hist.Count -eq 0) {
        $headText = (@($artist, $songTitle) | Where-Object { $_ }) -join ' - '
        if (-not $headText) { $headText = 'lyrics' }
        [void]$hist.Add((ConvertTo-VsComment $headText $lang))
    }
    # the same line shown again (e.g. by a preview) replaces itself
    if ($hist.Count -gt 1 -and [string]$hist[$hist.Count - 1].src -ceq $clean) { $hist.RemoveAt($hist.Count - 1) }
    $item = if ($clean -eq ([string][char]0x266A)) { ConvertTo-VsComment $clean $lang $clean } else { ConvertTo-VsCode $clean $lang }
    [void]$hist.Add($item)
    while ($hist.Count -gt 60) { $hist.RemoveAt(0); $script:vsBase++ }

    $fontSize = 19.0; $lineH = 28.0
    $m = Get-VsMetrics $fontSize
    $cw = [double]$m.cw
    $listH = [Math]::Max(80, [Math]::Min(900, [double]$cfg.igHeight))
    $visible = [Math]::Max(3, [int][Math]::Floor($listH / $lineH))
    $count = $hist.Count
    $scrolling = ($count -gt $visible)
    $first = [Math]::Max(0, $count - ($visible + 1))
    $maxCols = 0
    for ($i = $first; $i -lt $count; $i++) { $maxCols = [Math]::Max($maxCols, ([string]$hist[$i].text).Length) }
    $codeW = [Math]::Max(520.0, ($maxCols + 4) * $cw)
    $panelW = 62 + $codeW + 34
    $edH = $visible * $lineH + 8

    # ----- timing (ms, for speed 100% and a line of 4 seconds) -----
    $keys = [int]$item.typed
    $typeMs = [Math]::Max(600, [Math]::Min(2200, [int]($keys * 34)))
    $tScroll = if ($scrolling) { 220 } else { 0 }
    $tType0 = $tScroll + 220
    $total = $tType0 + $typeMs + 900
    $secs = if ($script:lineSecs -gt 0) { [double]$script:lineSecs } else { 4.0 }
    $fit = [Math]::Max(0.45, [Math]::Min(1.0, ($secs * 800) / $total))
    $script:igK = $fit / ([Math]::Max(0.3, [double]$cfg.speed / 100))
    if ($script:sceneStatic) { $script:igK = 0.001 }

    # ----- window frame -----
    $box = New-Object System.Windows.Controls.Border
    $box.CornerRadius = New-Object System.Windows.CornerRadius(10)
    $box.Background = New-ComicBrush $c.bg
    $box.BorderBrush = New-ComicBrush $c.edge
    $box.BorderThickness = New-Object System.Windows.Thickness(1)
    $box.Width = 48 + $panelW + 2
    $box.HorizontalAlignment = 'Center'; $box.VerticalAlignment = 'Center'
    $box.Effect = New-IgShadow 26 5 0.55
    $outer = New-Object System.Windows.Controls.Grid
    [void]$outer.RowDefinitions.Add((New-VsRowDef 34)); [void]$outer.RowDefinitions.Add((New-VsRowDef 0)); [void]$outer.RowDefinitions.Add((New-VsRowDef 26))

    # title bar: logo, menu, file name, window buttons
    $titleBar = New-Object System.Windows.Controls.Border
    $titleBar.Background = New-ComicBrush $c.title
    $titleBar.CornerRadius = New-Object System.Windows.CornerRadius(9, 9, 0, 0)
    $titleGrid = New-Object System.Windows.Controls.Grid
    [void]$titleGrid.ColumnDefinitions.Add((New-VsColDef 0)); [void]$titleGrid.ColumnDefinitions.Add((New-VsColDef 0)); [void]$titleGrid.ColumnDefinitions.Add((New-VsColDef 0))
    $titleGrid.ColumnDefinitions[1].Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    $left = New-Object System.Windows.Controls.StackPanel
    $left.Orientation = 'Horizontal'; $left.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
    $logo = New-Object System.Windows.Controls.Border
    $logo.Width = 18; $logo.Height = 18; $logo.CornerRadius = New-Object System.Windows.CornerRadius(4)
    $logo.Background = New-ComicBrush '#FF2489CA'; $logo.VerticalAlignment = 'Center'
    $logoGlyph = New-VsGlyph 0xE943 11 '#FFFFFFFF'
    $logoGlyph.HorizontalAlignment = 'Center'; $logoGlyph.VerticalAlignment = 'Center'
    $logo.Child = $logoGlyph
    $menu = New-VsLabel 'File    Edit    Selection    View    Go    Run    ...' 12 $c.titleText
    $menu.Margin = New-Object System.Windows.Thickness(14, 0, 0, 0)
    [void]$left.Children.Add($logo); [void]$left.Children.Add($menu)
    [System.Windows.Controls.Grid]::SetColumn($left, 0)
    $titleText = New-VsLabel "$file - Visual Studio Code" 12 $c.titleText
    $titleText.HorizontalAlignment = 'Center'; $titleText.TextTrimming = 'CharacterEllipsis'; $titleText.Margin = New-Object System.Windows.Thickness(8, 0, 8, 0)
    [System.Windows.Controls.Grid]::SetColumn($titleText, 1)
    $buttons = New-Object System.Windows.Controls.StackPanel
    $buttons.Orientation = 'Horizontal'; $buttons.Margin = New-Object System.Windows.Thickness(0, 0, 14, 0)
    foreach ($code in 0xE921, 0xE922, 0xE8BB) {
        $g = New-VsGlyph $code 10 $c.titleText
        $g.VerticalAlignment = 'Center'; $g.Margin = New-Object System.Windows.Thickness(12, 0, 0, 0)
        [void]$buttons.Children.Add($g)
    }
    [System.Windows.Controls.Grid]::SetColumn($buttons, 2)
    [void]$titleGrid.Children.Add($left); [void]$titleGrid.Children.Add($titleText); [void]$titleGrid.Children.Add($buttons)
    $titleBar.Child = $titleGrid
    [System.Windows.Controls.Grid]::SetRow($titleBar, 0)

    # middle: activity bar + tabs + breadcrumb + editor
    $mid = New-Object System.Windows.Controls.Grid
    [void]$mid.ColumnDefinitions.Add((New-VsColDef 48)); [void]$mid.ColumnDefinitions.Add((New-VsColDef 0))
    $activity = New-Object System.Windows.Controls.Border
    $activity.Background = New-ComicBrush $c.act
    $activityGrid = New-Object System.Windows.Controls.Grid
    $topIcons = New-Object System.Windows.Controls.StackPanel
    $botIcons = New-Object System.Windows.Controls.StackPanel
    $botIcons.VerticalAlignment = 'Bottom'
    $iconIndex = 0
    foreach ($code in 0xE8A5, 0xE721, 0xE943) {
        $slot = New-Object System.Windows.Controls.Grid
        $slot.Height = 48
        $g = New-VsGlyph $code 21 $(if ($iconIndex -eq 0) { $c.actOn } else { $c.actIcon })
        $g.HorizontalAlignment = 'Center'; $g.VerticalAlignment = 'Center'
        [void]$slot.Children.Add($g)
        if ($iconIndex -eq 0) {
            $mark = New-Object System.Windows.Controls.Border
            $mark.Width = 2; $mark.HorizontalAlignment = 'Left'; $mark.Background = New-ComicBrush $c.actOn
            [void]$slot.Children.Add($mark)
        }
        [void]$topIcons.Children.Add($slot)
        $iconIndex++
    }
    foreach ($code in 0xE77B, 0xE713) {
        $slot = New-Object System.Windows.Controls.Grid
        $slot.Height = 48
        $g = New-VsGlyph $code 21 $c.actIcon
        $g.HorizontalAlignment = 'Center'; $g.VerticalAlignment = 'Center'
        [void]$slot.Children.Add($g)
        [void]$botIcons.Children.Add($slot)
    }
    [void]$activityGrid.Children.Add($topIcons); [void]$activityGrid.Children.Add($botIcons)
    $activity.Child = $activityGrid
    [System.Windows.Controls.Grid]::SetColumn($activity, 0)

    $editorCol = New-Object System.Windows.Controls.Grid
    [void]$editorCol.RowDefinitions.Add((New-VsRowDef 36)); [void]$editorCol.RowDefinitions.Add((New-VsRowDef 24)); [void]$editorCol.RowDefinitions.Add((New-VsRowDef 0))
    [System.Windows.Controls.Grid]::SetColumn($editorCol, 1)
    # tabs
    $tabs = New-Object System.Windows.Controls.Border
    $tabs.Background = New-ComicBrush $c.tabs
    $tabRow = New-Object System.Windows.Controls.StackPanel
    $tabRow.Orientation = 'Horizontal'
    $tabOn = New-Object System.Windows.Controls.Border
    $tabOn.Background = New-ComicBrush $c.tabOn; $tabOn.Padding = New-Object System.Windows.Thickness(14, 0, 10, 0)
    $tabOnRow = New-Object System.Windows.Controls.StackPanel
    $tabOnRow.Orientation = 'Horizontal'
    $badgeText = New-VsLabel ([string]$badge[0]) 11 ([string]$badge[1])
    $badgeText.FontWeight = [System.Windows.FontWeights]::Bold
    $tabName = New-VsLabel $file 14 $c.tabText
    $tabName.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0)
    $tabClose = New-VsGlyph 0xE711 9 $c.tabDim
    $tabClose.VerticalAlignment = 'Center'; $tabClose.Margin = New-Object System.Windows.Thickness(12, 0, 0, 0)
    [void]$tabOnRow.Children.Add($badgeText); [void]$tabOnRow.Children.Add($tabName); [void]$tabOnRow.Children.Add($tabClose)
    $tabOn.Child = $tabOnRow
    $tabOff = New-Object System.Windows.Controls.Border
    $tabOff.Background = New-ComicBrush $c.tabOff; $tabOff.Padding = New-Object System.Windows.Thickness(14, 0, 14, 0)
    $tabOffName = New-VsLabel 'README.md' 14 $c.tabDim
    $tabOff.Child = $tabOffName
    [void]$tabRow.Children.Add($tabOn); [void]$tabRow.Children.Add($tabOff)
    $tabs.Child = $tabRow
    [System.Windows.Controls.Grid]::SetRow($tabs, 0)
    # breadcrumb
    $crumb = New-VsLabel ('lyrics  ' + [char]0x203A + '  ' + $file) 12 $c.crumb
    $crumb.Margin = New-Object System.Windows.Thickness(16, 0, 0, 0)
    [System.Windows.Controls.Grid]::SetRow($crumb, 1)

    # the editor: the lines sit in a panel that slides up when a new line is added
    $editorHost = New-Object System.Windows.Controls.Border
    $editorHost.Height = $edH; $editorHost.ClipToBounds = $true
    $canvas = New-Object System.Windows.Controls.Canvas
    $canvas.Width = $panelW; $canvas.Height = $edH
    $rows = New-Object System.Windows.Controls.StackPanel
    $rows.Width = $panelW
    $rowsXf = New-IgXf $rows
    [System.Windows.Controls.Canvas]::SetLeft($rows, 0)
    [System.Windows.Controls.Canvas]::SetTop($rows, $(if ($scrolling) { 4 - $lineH } else { 4.0 }))
    $current = $null
    for ($i = $first; $i -lt $count; $i++) {
        $isNew = ($i -eq $count - 1)
        $made = New-VsRow $hist[$i] ($script:vsBase + $i + 1) $isNew $c $m $fontSize $lineH $codeW
        if ($isNew) { $current = $made }
        [void]$rows.Children.Add($made.row)
    }
    [void]$canvas.Children.Add($rows)
    $editorHost.Child = $canvas
    [System.Windows.Controls.Grid]::SetRow($editorHost, 2)
    [void]$editorCol.Children.Add($tabs); [void]$editorCol.Children.Add($crumb); [void]$editorCol.Children.Add($editorHost)
    [void]$mid.Children.Add($activity); [void]$mid.Children.Add($editorCol)
    [System.Windows.Controls.Grid]::SetRow($mid, 1)

    # status bar
    $statusBar = New-Object System.Windows.Controls.Border
    $statusBar.Background = New-ComicBrush $c.status
    $statusBar.CornerRadius = New-Object System.Windows.CornerRadius(0, 0, 9, 9)
    $statusGrid = New-Object System.Windows.Controls.Grid
    [void]$statusGrid.ColumnDefinitions.Add((New-VsColDef 0)); [void]$statusGrid.ColumnDefinitions.Add((New-VsColDef 0))
    $statusGrid.ColumnDefinitions[0].Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    $branch = New-VsLabel 'main*' 12 $c.statusText
    $branch.Margin = New-Object System.Windows.Thickness(14, 0, 0, 0)
    $branch.HorizontalAlignment = 'Left'
    $right = New-Object System.Windows.Controls.StackPanel
    $right.Orientation = 'Horizontal'; $right.Margin = New-Object System.Windows.Thickness(0, 0, 14, 0)
    $lnCol = New-VsLabel 'Ln 1, Col 1' 12 $c.statusText
    [void]$right.Children.Add($lnCol)
    foreach ($label in 'Spaces: 2', 'UTF-8', 'LF', $langName) {
        $item2 = New-VsLabel $label 12 $c.statusText
        $item2.Margin = New-Object System.Windows.Thickness(16, 0, 0, 0)
        [void]$right.Children.Add($item2)
    }
    [System.Windows.Controls.Grid]::SetColumn($branch, 0); [System.Windows.Controls.Grid]::SetColumn($right, 1)
    [void]$statusGrid.Children.Add($branch); [void]$statusGrid.Children.Add($right)
    $statusBar.Child = $statusGrid
    [System.Windows.Controls.Grid]::SetRow($statusBar, 2)

    [void]$outer.Children.Add($titleBar); [void]$outer.Children.Add($mid); [void]$outer.Children.Add($statusBar)
    $box.Child = $outer

    # the window follows the text size setting and the "ukuran" slider, and is shrunk to fit the lyric window
    $factor = [Math]::Max(0.3, [Math]::Min(3.0, ([double]$cfg.size / 46) * ([double]$cfg.igSize / 100)))
    $box.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($factor, $factor)
    $vb = New-Object System.Windows.Controls.Viewbox
    $vb.Stretch = 'Uniform'; $vb.StretchDirection = 'DownOnly'
    $vb.Width = $areaW; $vb.Height = $areaH
    $vb.Child = $box
    [void]$collage.Children.Add($vb)
    Register-Scene $vb $box 'vs' $spec (Get-IgT ($tType0 + $typeMs)) ($hist.Count -le 2)

    # ----- play -----
    $yProp = [System.Windows.Media.TranslateTransform]::YProperty
    $xProp = [System.Windows.Media.TranslateTransform]::XProperty
    $opProp = [System.Windows.UIElement]::OpacityProperty
    # the editor scrolls up by one line and the new line fades in
    if ($scrolling) { Start-IgAnim $rowsXf.move $yProp $lineH 0 (Get-IgT $tScroll) $script:igEaseIO 0 }
    Start-IgAnim $current.row $opProp 0 1 (Get-IgT 200) $null 0
    # the keyboard: letter n appears at times[n]
    $times = @(for ($n = 0; $n -le $keys; $n++) { Get-IgT ($typeMs * $n / $keys) })
    $delay = Get-IgT $tType0
    $caretX = @(for ($n = 0; $n -le $keys; $n++) { $n * $cw })
    Start-IgKeys $current.caretXf $xProp $caretX $times $false $delay
    $widths = @(for ($n = 0; $n -le $keys; $n++) { $n * $cw + $(if ($n -eq $keys) { 6 } else { 0 }) })
    Start-VsClip $current.clip $widths $times $lineH $delay
    if ($current.b) {
        # the closing part (quote, bracket, tag) is added by the editor as soon as the opening part is typed
        $headLen = [Math]::Min($keys, [int]$item.head)
        $bValues = @($headLen * $cw); $bTimes = @(0)
        for ($n = $headLen; $n -le $keys; $n++) { $bValues += ($n * $cw); $bTimes += [int]$times[$n] }
        Start-IgKeys $current.bXf $xProp $bValues $bTimes $false $delay
        Start-IgKeys $current.b $opProp @(0, 1) @(0, [int]$times[$headLen]) $false $delay
    }
    # the cursor blinks once the line is typed
    $blink = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $blink.BeginTime = [TimeSpan]::FromMilliseconds($delay + (Get-IgT $typeMs))
    $blink.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([TimeSpan]::FromSeconds(40))
    foreach ($pair in @(@(1.0, 0), @(0.0, 530), @(0.0, 1060))) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds([int]$pair[1]))
        [void]$blink.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteDoubleKeyFrame([double]$pair[0], $time)))
    }
    $current.caret.BeginAnimation($opProp, $blink)
    Start-VsStatus $lnCol ($script:vsBase + $count) $keys $times $delay
}

# ---------- Instagram / VS Code scene: drag, resize (edit mode) and liquid look ----------
$scenePad = $window.FindName('ScenePad'); $sceneMove = $window.FindName('SceneMove')
$sceneGrip = $window.FindName('SceneGrip'); $sceneGripH = $window.FindName('SceneGripH'); $sceneLabel = $window.FindName('SceneLabel')
$script:sceneAnchor = New-Object System.Windows.Point(0, 0)
$script:sceneHeight = 230.0
$script:sceneLast = [long]0

# where the scene really is on the screen (inside the lyric window), or $null
function Get-SceneRect {
    $s = $script:scene
    if (-not $s) { return $null }
    try {
        $s.child.UpdateLayout()
        $w = [double]$s.child.ActualWidth; $h = [double]$s.child.ActualHeight
        if ($w -le 0 -or $h -le 0) { return $null }
        return $s.child.TransformToAncestor($rootGrid).TransformBounds((New-Object System.Windows.Rect(0, 0, $w, $h)))
    } catch { return $null }
}
# the scene sits in the middle of the lyric area, moved by igX / igY
function Set-ScenePos {
    $s = $script:scene
    if (-not $s) { return }
    $areaW = [double]$collage.Width; $areaH = [double]$collage.Height
    $x = [Math]::Max(-$areaW, [Math]::Min($areaW, [double]$cfg.igX))
    $y = [Math]::Max(-$areaH, [Math]::Min($areaH, [double]$cfg.igY))
    [System.Windows.Controls.Canvas]::SetLeft($s.vb, $x); [System.Windows.Controls.Canvas]::SetTop($s.vb, $y)
}
function Set-SceneScale {
    $s = $script:scene
    if (-not $s) { return }
    $f = [Math]::Max(0.3, [Math]::Min(3.0, ([double]$cfg.size / 46) * ([double]$cfg.igSize / 100)))
    $s.child.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($f, $f)
}
# after a resize the top-left corner of the scene stays where it was when the drag started
function Fix-SceneAnchor {
    $r = Get-SceneRect
    if ($null -eq $r) { return }
    $dx = $script:sceneAnchor.X - $r.X; $dy = $script:sceneAnchor.Y - $r.Y
    if ([Math]::Abs($dx) -lt 0.5 -and [Math]::Abs($dy) -lt 0.5) { return }
    $cfg.igX = [double]$cfg.igX + $dx; $cfg.igY = [double]$cfg.igY + $dy
    Set-ScenePos
}
# the blue frame and its handles follow the scene
function Update-ScenePad {
    if (-not $script:editing -or -not $script:scene) { $scenePad.Visibility = 'Collapsed'; return }
    $r = Get-SceneRect
    if ($null -eq $r) { $scenePad.Visibility = 'Collapsed'; return }
    $scenePad.Visibility = 'Visible'
    $sceneMove.Width = $r.Width; $sceneMove.Height = $r.Height
    [System.Windows.Controls.Canvas]::SetLeft($sceneMove, $r.X); [System.Windows.Controls.Canvas]::SetTop($sceneMove, $r.Y)
    [System.Windows.Controls.Canvas]::SetLeft($sceneGrip, $r.Right - 12); [System.Windows.Controls.Canvas]::SetTop($sceneGrip, $r.Bottom - 12)
    [System.Windows.Controls.Canvas]::SetLeft($sceneGripH, $r.X + $r.Width / 2 - 28); [System.Windows.Controls.Canvas]::SetTop($sceneGripH, $r.Bottom - 8)
    $name = if ($script:scene.kind -eq 'vs') { 'VS Code' } else { 'Instagram' }
    $sceneLabel.Text = "$name  -  ukuran $([int][Math]::Round([double]$cfg.igSize))%  -  tinggi $([int][Math]::Round([double]$cfg.igHeight)) px"
    [System.Windows.Controls.Canvas]::SetLeft($sceneLabel, $r.X); [System.Windows.Controls.Canvas]::SetTop($sceneLabel, [Math]::Max(0, $r.Y - 30))
}
# builds the same line again in its final state (used while dragging)
function Rebuild-Scene {
    $spec = $script:sceneSpec
    if (-not $script:scene -or -not $spec) { return }
    $was = $script:sceneStatic
    $script:sceneStatic = $true
    try {
        if ($spec.ContainsKey('ig')) { Build-Instagram $script:sceneText $spec } else { Build-VsCode $script:sceneText $spec }
    } catch { Write-Log "scene rebuild: $_ $($_.ScriptStackTrace)" }
    finally { $script:sceneStatic = $was }
}
# at most ten rebuilds a second while the handle is dragged
function Refresh-Scene {
    $now = $script:uptime.ElapsedMilliseconds
    if ($now - $script:sceneLast -lt 100) { return }
    $script:sceneLast = $now
    Rebuild-Scene
    Update-ScenePad
}
function Resize-Scene([double]$ratio) {
    $r0 = Get-SceneRect
    if ($null -eq $r0 -or $r0.Width -lt 20) { return }
    $old = [double]$cfg.igSize
    $new = [Math]::Max(40.0, [Math]::Min(250.0, $old * $ratio))
    if ([Math]::Abs($new - $old) -lt 0.01) { return }
    $cfg.igSize = $new; Set-SceneScale
    if ($ratio -gt 1) {
        $r1 = Get-SceneRect
        # the lyric area is full: do not grow past it (widen the area to get more room)
        if ($null -ne $r1 -and ($r1.Width / $r0.Width) -lt ($ratio - 0.01)) {
            $cfg.igSize = [Math]::Max($old, $old * ($r1.Width / $r0.Width)); Set-SceneScale
        }
    }
    Fix-SceneAnchor
}
# shows a sample of the Instagram / VS Code scene while positions are edited
function Update-SceneEdit {
    if (-not $script:editing) { $script:sceneAnim = $null; $scenePad.Visibility = 'Collapsed'; return }
    $pick = $script:sceneAnim
    if (-not $pick) {
        $index = [Array]::IndexOf($animNames, [string]$cfg.anim)
        if ($index -ge 0 -and ($anims[$index].ContainsKey('ig') -or $anims[$index].ContainsKey('vs'))) { $pick = [string]$cfg.anim }
    }
    if (-not $pick) { $scenePad.Visibility = 'Collapsed'; return }
    $script:forceAnim = $pick
    try { Show-Preview } catch { Write-Log "scene edit: $_ $($_.ScriptStackTrace)" }
    finally { $script:forceAnim = $null }
}
function Start-SceneEdit([string]$animName) {
    $script:sceneAnim = $animName
    if ($script:editing) { Update-SceneEdit } else { Switch-Edit }
}

$sceneMove.add_DragDelta({
    param($sender, $e)
    try {
        $r = Get-SceneRect
        if ($null -eq $r) { return }
        # the scene stays inside the lyric window
        $dx = [Math]::Max(-$r.X, [Math]::Min($window.Width - $r.Right, $e.HorizontalChange))
        $dy = [Math]::Max(-$r.Y, [Math]::Min($window.Height - $r.Bottom, $e.VerticalChange))
        $cfg.igX = [double]$cfg.igX + $dx; $cfg.igY = [double]$cfg.igY + $dy
        Set-ScenePos
        Update-ScenePad
    } catch { Write-Log "scene move: $_" }
})
$sceneMove.add_DragCompleted({ Save-Config })
$sceneMove.add_MouseWheel({
    param($sender, $e)
    try {
        $r = Get-SceneRect
        if ($null -eq $r) { return }
        $script:sceneAnchor = New-Object System.Windows.Point($r.X, $r.Y)
        Resize-Scene ([Math]::Pow(1.05, $e.Delta / 120.0))
        Update-ScenePad
        Save-Config
        $e.Handled = $true
    } catch { Write-Log "scene wheel: $_" }
})
$sceneGrip.add_DragStarted({
    $r = Get-SceneRect
    if ($null -ne $r) { $script:sceneAnchor = New-Object System.Windows.Point($r.X, $r.Y) }
})
$sceneGrip.add_DragDelta({
    param($sender, $e)
    try {
        $r = Get-SceneRect
        if ($null -eq $r) { return }
        $ratio = 1 + ($e.HorizontalChange / $r.Width + $e.VerticalChange / $r.Height) / 2
        Resize-Scene ([Math]::Max(0.5, [Math]::Min(2.0, $ratio)))
        Update-ScenePad
    } catch { Write-Log "scene resize: $_" }
})
$sceneGrip.add_DragCompleted({ Save-Config })
$sceneGripH.add_DragStarted({
    $r = Get-SceneRect
    if ($null -ne $r) { $script:sceneAnchor = New-Object System.Windows.Point($r.X, $r.Y) }
    $script:sceneHeight = [double]$cfg.igHeight
})
$sceneGripH.add_DragDelta({
    param($sender, $e)
    try {
        $s = $script:scene
        $r = Get-SceneRect
        if ($null -eq $r -or -not $s) { return }
        # screen pixels -> pixels of the scene itself
        $natural = [double]$s.child.ActualWidth
        $k = if ($natural -gt 0) { $r.Width / $natural } else { 1.0 }
        if ($k -lt 0.05) { $k = 1.0 }
        $script:sceneHeight = [Math]::Max(80.0, [Math]::Min(700.0, $script:sceneHeight + $e.VerticalChange / $k))
        $cfg.igHeight = [Math]::Round($script:sceneHeight)
        Refresh-Scene
        Fix-SceneAnchor
        Update-ScenePad
    } catch { Write-Log "scene height: $_" }
})
$sceneGripH.add_DragCompleted({
    try { $script:sceneLast = [long]0; Refresh-Scene; Fix-SceneAnchor; Update-ScenePad } catch { Write-Log "scene height: $_" }
    Save-Config
})

# ----- liquid look of the scene: the window wobbles like jelly, soft blobs drift behind it, ripples spread when the line lands -----
function Start-LiquidLoop($target, $property, [double]$from, [double]$to, [double]$seconds) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($from, $to, (New-Object System.Windows.Duration([TimeSpan]::FromSeconds($seconds))))
    $a.AutoReverse = $true
    $a.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([TimeSpan]::FromSeconds(24))
    $a.EasingFunction = New-Object System.Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [Math]::Max(10, [int]$cfg.motionFps))
    $target.BeginAnimation($property, $a)
}
function Scale-LiquidValues($values, [double]$power, [bool]$keepFirst) {
    $out = @()
    for ($i = 0; $i -lt $values.Count; $i++) {
        $v = [double]$values[$i]
        if ($i -eq 0 -and $keepFirst) { $out += $v } else { $out += [Math]::Max(0.02, 1 + ($v - 1) * $power) }
    }
    $out
}
function Start-LiquidScene($vb, $child, [string]$kind, [bool]$light, [int]$landMs, [bool]$first) {
    $power = [Math]::Max(0.2, [Math]::Min(2.0, [double]$cfg.liqPower / 100))
    $speed = [Math]::Max(0.3, [double]$cfg.speed / 100)

    # --- jelly: the whole window squashes and stretches (a big one when the song starts, a small one for every new line) ---
    $sc = New-Object System.Windows.Media.ScaleTransform(1, 1)
    $sk = New-Object System.Windows.Media.SkewTransform(0, 0)
    $grp = New-Object System.Windows.Media.TransformGroup
    [void]$grp.Children.Add($sc); [void]$grp.Children.Add($sk)
    $child.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    $child.RenderTransform = $grp
    if ($first) {
        $sx = @(0.12, 1.16, 0.93, 1.05, 0.99, 1.0); $sy = @(0.12, 0.82, 1.1, 0.96, 1.02, 1.0); $kk = @(-9, 6, -3, 1, 0, 0)
        $ms = 1200 / $speed
        $t = @(0, 0.28, 0.5, 0.7, 0.86, 1.0)
        $ts = @($t | ForEach-Object { [Math]::Round($ms * $_) })
        $vb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 1 ([int](300 / $speed))))
    } else {
        $sx = @(1.0, 1.014, 0.994, 1.004, 1.0); $sy = @(1.0, 0.984, 1.007, 0.998, 1.0); $kk = @(0, 0.8, -0.5, 0.2, 0)
        $ts = @(0, 140, 315, 525, 700)
    }
    $sx = @(Scale-LiquidValues $sx $power $first); $sy = @(Scale-LiquidValues $sy $power $first)
    $kk = @($kk | ForEach-Object { [double]$_ * $power })
    # when the line lands the window gives one more small wobble
    $land = [Math]::Max([int]$landMs, [int]$ts[$ts.Count - 1] + 60)
    $sx += @(1.0, 0.988, 1.01, 0.998, 1.0); $sy += @(1.0, 1.012, 0.992, 1.002, 1.0); $kk += @(0.0, -0.8, 0.5, -0.2, 0.0)
    $ts += @($land, ($land + 150), ($land + 330), ($land + 560), ($land + 800))
    $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-LiquidKeys $sx $ts 1))
    $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-LiquidKeys $sy $ts 1))
    $sk.BeginAnimation([System.Windows.Media.SkewTransform]::AngleXProperty, (New-LiquidKeys $kk $ts 1))

    # --- soft blobs and ripples behind the window ---
    $rect = $null
    try {
        $child.UpdateLayout()
        $w = [double]$child.ActualWidth; $h = [double]$child.ActualHeight
        if ($w -gt 0 -and $h -gt 0) { $rect = $child.TransformToAncestor($collage).TransformBounds((New-Object System.Windows.Rect(0, 0, $w, $h))) }
    } catch { }
    if ($null -eq $rect) { return }
    $cx = $rect.X + $rect.Width / 2; $cy = $rect.Y + $rect.Height / 2
    $span = [Math]::Max($rect.Width, $rect.Height)
    $pal = if ($kind -eq 'ig') {
        if ($light) { @('#FFFFB36B', '#FFFF7BA9', '#FFB08CFF') } else { @('#FFFF3C8E', '#FFFFA62E', '#FF8A3CFF') }
    } else {
        if ($light) { @('#FF7CC4FF', '#FFB9A2FF', '#FF8EEBD6') } else { @('#FF007ACC', '#FF7C5CFF', '#FF1ED6B5') }
    }
    $areaW = [double]$collage.Width; $areaH = [double]$collage.Height
    if ($cfg.liqBlobs) {
        $layer = New-Object System.Windows.Controls.Canvas
        $layer.Width = $areaW; $layer.Height = $areaH; $layer.IsHitTestVisible = $false
        $layout = @(@(-0.40, -0.28, 0.62), @(0.40, -0.16, 0.56), @(0.02, 0.40, 0.66))
        for ($i = 0; $i -lt 3; $i++) {
            $d = $span * $layout[$i][2]
            $blob = New-Object System.Windows.Shapes.Ellipse
            # the soft edge is part of the brush: same look as a 34 px blur, without a shader on every frame
            $outer = $d + 68
            $tint = [System.Windows.Media.ColorConverter]::ConvertFromString($pal[$i])
            $soft = New-Object System.Windows.Media.RadialGradientBrush
            foreach ($stop in @(@(255, 0.0), @(255, [Math]::Max(0.0, ($d - 68) / $outer)), @(128, ($d / $outer)), @(0, 1.0))) {
                $soft.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.Color]::FromArgb([byte]$stop[0], $tint.R, $tint.G, $tint.B), [double]$stop[1])))
            }
            $soft.Freeze()
            $blob.Width = $outer; $blob.Height = $outer
            $blob.Fill = $soft
            $blob.Opacity = 0
            [System.Windows.Controls.Canvas]::SetLeft($blob, $cx + $span * $layout[$i][0] - $outer / 2)
            [System.Windows.Controls.Canvas]::SetTop($blob, $cy + $span * $layout[$i][1] * 0.8 - $outer / 2)
            $bs = New-Object System.Windows.Media.ScaleTransform(1, 1)
            $bm = New-Object System.Windows.Media.TranslateTransform(0, 0)
            $bg = New-Object System.Windows.Media.TransformGroup
            [void]$bg.Children.Add($bs); [void]$bg.Children.Add($bm)
            $blob.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
            $blob.RenderTransform = $bg
            [void]$layer.Children.Add($blob)
            $blob.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 (0.5 * [Math]::Min(1.0, $power)) 700))
            if (-not $script:fxSleep) {
                Start-LiquidLoop $bm ([System.Windows.Media.TranslateTransform]::XProperty) (-$span * 0.07 * $power) ($span * 0.07 * $power) (3.4 + $i * 1.3)
                Start-LiquidLoop $bm ([System.Windows.Media.TranslateTransform]::YProperty) ($span * 0.05 * $power) (-$span * 0.05 * $power) (4.1 + $i * 0.9)
                Start-LiquidLoop $bs ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 0.88 (1.0 + 0.14 * $power) (2.6 + $i * 0.8)
                Start-LiquidLoop $bs ([System.Windows.Media.ScaleTransform]::ScaleYProperty) (1.0 + 0.14 * $power) 0.88 (3.1 + $i * 0.7)
            }
        }
        $collage.Children.Insert(0, $layer)
    }
    $rip = New-Object System.Windows.Controls.Canvas
    $rip.Width = $areaW; $rip.Height = $areaH; $rip.IsHitTestVisible = $false
    for ($i = 0; $i -lt 2; $i++) {
        $d = $span * 0.9
        $ring = New-Object System.Windows.Shapes.Ellipse
        $ring.Width = $d; $ring.Height = $d
        $ring.Stroke = New-ComicBrush $pal[$i]; $ring.StrokeThickness = 3 - $i
        $ring.Opacity = 0
        [System.Windows.Controls.Canvas]::SetLeft($ring, $cx - $d / 2); [System.Windows.Controls.Canvas]::SetTop($ring, $cy - $d / 2)
        $rs = New-Object System.Windows.Media.ScaleTransform(0.35, 0.35)
        $ring.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
        $ring.RenderTransform = $rs
        [void]$rip.Children.Add($ring)
        $delay = [int]($land + $i * 220)
        $grow = New-Anim 0.35 1.25 1100
        $grow.BeginTime = [TimeSpan]::FromMilliseconds($delay)
        $rs.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $grow)
        $grow2 = New-Anim 0.35 1.25 1100
        $grow2.BeginTime = [TimeSpan]::FromMilliseconds($delay)
        $rs.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $grow2)
        $ring.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-LiquidKeys @(0, (0.6 * [Math]::Min(1.0, $power)), 0) @(0, 0.12, 1.0) 1100 $delay))
    }
    $collage.Children.Insert($(if ($cfg.liqBlobs) { 1 } else { 0 }), $rip)
}
function Register-Scene($vb, $child, [string]$kind, $spec, [int]$landMs, [bool]$first) {
    $script:scene = @{ vb = $vb; child = $child; kind = $kind }
    try { Set-ScenePos } catch { Write-Log "scene pos: $_" }
    if ($script:sceneStatic -or -not $spec.ContainsKey('liquid')) { return }
    try { Start-LiquidScene $vb $child $kind ([string]$spec['theme'] -eq 'light') $landMs $first } catch { Write-Log "liquid scene: $_ $($_.ScriptStackTrace)" }
}

function Convert-Case([string]$s) {
    switch ([int]$cfg.textCase) {
        1 { return $s.ToUpper() }
        2 { return $s.ToLower() }
        3 { return [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ToTitleCase($s.ToLower()) }
    }
    return $s
}
# how often the draw timer runs (lyric sync and highlight); entry animations of the letters always step at 50 ms or faster
function Get-DrawMs { [int](1000 / [Math]::Max(10, [Math]::Min(60, [int]$cfg.drawFps))) }
# ---------- code typing ----------
# A lyric line becomes: head (typed first) + body (typed last, inside) + tail (closing part, inserted by the "editor")
$script:codeLangs = 'js', 'py', 'cpp', 'html'
$script:codeTurn = -1
function ConvertTo-Code([string]$text, [string]$lang) {
    $clean = ($text -replace '\s+', ' ').Trim()
    $first, $rest = $clean -split ' ', 2
    $rest = [string]$rest
    # identifier rules: letters, digits and _ only, never starting with a digit
    $name = ([string]$first) -replace '[^\p{L}\p{Nd}_]', ''
    if (-not $name) { $name = 'song'; $rest = $clean }
    if ($name -cne $name.ToUpper() -or $name.Length -eq 1) { $name = $name.ToLower() }
    if ($name -match '^\d') { $name = "_$name" }
    $quoted = $clean.Replace('\', '\\').Replace('"', '\"')
    switch ($lang) {
        'py'    { $head = 'print("'; $body = $quoted; $tail = '")' }
        'cpp'   { $head = 'std::cout << "'; $body = $quoted; $tail = '";' }
        'html'  {
            $tag = $name -replace '[^A-Za-z0-9]', ''
            if ($tag -notmatch '^[A-Za-z]' -or -not $rest) { $tag = 'p'; $rest = $clean }
            $head = "<$tag>"; $body = $rest.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;'); $tail = "</$tag>"
        }
        default {
            if ($rest) { $head = "$name.("; $body = $rest; $tail = ');' }
            else { $head = "$name("; $body = ''; $tail = ');' }
        }
    }
    @{ head = $head; body = $body; tail = $tail }
}
# what is on screen after $typed keystrokes; the closing part appears by itself once the opening is typed
function Get-CodeFrame($code, [int]$typed) {
    $h = $code.head.Length
    if ($typed -lt $h) { return $code.head.Substring(0, [Math]::Max(0, $typed)) + '|' }
    $k = [Math]::Min($code.body.Length, $typed - $h)
    $code.head + $code.body.Substring(0, $k) + '|' + $code.tail
}

function Show-Line([string]$text, [string]$following) {
    if ($script:previewTimer) { $script:previewTimer.Stop() }
    $text = Convert-Case $text
    $following = Convert-Case $following
    if ($script:shownText -and $script:shownText -cne $text) { Push-Trail $script:shownText }
    $script:shownText = $text
    if ($script:forceAnim) { $script:variant = [Array]::IndexOf($animNames, [string]$script:forceAnim) }
    elseif ($cfg.genreAuto -and $script:fromSong -and $script:genrePool.Count -gt 0) { $script:variant = [Array]::IndexOf($animNames, [string]$script:genrePool[$rand.Next($script:genrePool.Count)]) }
    elseif ($cfg.anim -eq 'random') { $script:variant = $rand.Next($anims.Count) }
    elseif ($animNames -contains $cfg.anim) { $script:variant = [Array]::IndexOf($animNames, [string]$cfg.anim) }
    else { $script:variant = ($script:variant + 1) % $anims.Count }
    $spec = $anims[$script:variant]
    $speed = [double]$cfg.speed / 100
    # the collage replaces the normal text block for this line
    $isIg = $spec.ContainsKey('ig')
    $isVs = $spec.ContainsKey('vs')
    $isCollage = $spec.ContainsKey('collage') -or $isIg -or $isVs
    $script:scene = $null
    if ($isIg -or $isVs) { $script:sceneText = $text; $script:sceneSpec = $spec }
    $stage.Visibility = if ($isCollage) { 'Hidden' } else { 'Visible' }
    $collage.Visibility = if ($isCollage) { 'Visible' } else { 'Collapsed' }
    if ($isIg) { try { Build-Instagram $text $spec } catch { Write-Log "instagram: $_ $($_.ScriptStackTrace)" } }
    elseif ($isVs) { try { Build-VsCode $text $spec } catch { Write-Log "vscode: $_ $($_.ScriptStackTrace)" } }
    elseif ($isCollage) { try { Build-Collage $text $spec } catch { Write-Log "kolase: $_ $($_.ScriptStackTrace)" } }
    else { $collage.Children.Clear() }
    $script:target = if ($cfg.stack) { $text -replace '\s+', "`n" } else { $text }
    $script:isCollage = $isCollage
    $script:order = @()
    if ([string]$spec['mode'] -eq 'randreveal' -and $script:target.Length -gt 0) { $script:order = @(0..($script:target.Length - 1) | Sort-Object { $rand.Next() }) }
    $script:code = $null
    if ([string]$spec['mode'] -eq 'code') {
        $lang = [string]$spec['lang']
        if ($lang -eq 'mix') { $script:codeTurn = ($script:codeTurn + 1) % $script:codeLangs.Count; $lang = $script:codeLangs[$script:codeTurn] }
        $script:code = ConvertTo-Code $text $lang
        $script:target = $script:code.head + $script:code.body + $script:code.tail
    }
    Clear-Jump
    if ($script:jumpOn -and -not $isCollage) { $probeRun.Text = $script:target; $script:rectCache = @{}; $script:probeDirty = $true }
    $script:mode = [string]$spec['mode']
    $script:steps = [Math]::Max(3, [int](14 / $speed))
    if ($script:mode -in 'typewriter', 'typepop') {
        # typing speed follows the length of the line (about 40 letters per second)
        $cps = if ($spec.ContainsKey('cps')) { [double]$spec['cps'] } else { 40.0 }
        $script:steps = [Math]::Max(5, [Math]::Min(36, [int][Math]::Ceiling($script:target.Length / ($cps * $speed * 0.05))))
    } elseif ($script:mode -eq 'code') {
        # about 30 keystrokes per second, never longer than 2.5 seconds
        $keys = $script:code.head.Length + $script:code.body.Length
        $script:steps = [Math]::Max(5, [Math]::Min(50, [int][Math]::Ceiling($keys / (30 * $speed * 0.05))))
    } elseif ($script:mode -eq 'popwords') {
        $words = @($script:target -split '\s+' | Where-Object { $_ }).Count
        $script:steps = [Math]::Max(4, [Math]::Min(30, [int][Math]::Round($words * 3 / $speed)))
    }
    $script:step = if ($script:mode) { $script:steps } else { 0 }
    $busyMs = [Math]::Min(50, (Get-DrawMs))
    if ($drawTimer -and $script:step -gt 0 -and $drawTimer.Interval.TotalMilliseconds -gt $busyMs) { $drawTimer.Interval = [TimeSpan]::FromMilliseconds($busyMs) }
    $script:progress = 0.0
    $script:caret = $script:mode -in 'typewriter', 'typepop'
    $script:lastSolved = 0
    $script:lastCut = -1
    if ($script:mode -in 'type', 'right', 'middle', 'words', 'typewriter', 'typepop', 'popwords') { Set-Text $script:target 0 0 } elseif ($script:mode -eq 'code') { Set-Text '|' } else { Set-Text $script:target }
    $next.Text = $following
    $jitter.X = 0; $jitter.Y = 0

    $ease = Get-Ease ([string]$spec['ease'])
    $ms = [int]($(if ($spec['ease']) { 850 } else { 600 }) / $speed)
    $stage.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 1 ([int](350 / $speed))))
    $move.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-Anim (Pick $spec 'x' 0) 0 $ms $ease))
    $move.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Anim (Pick $spec 'y' 0) 0 $ms $ease))
    $zoom.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-Anim (Pick $spec 'sx' 1) 1 $ms $ease))
    $zoom.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-Anim (Pick $spec 'sy' 1) 1 $ms $ease))
    $rotate.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, (New-Anim (Pick $spec 'r' 0) 0 $ms $ease))
    $skew.BeginAnimation([System.Windows.Media.SkewTransform]::AngleXProperty, (New-Anim (Pick $spec 'k' 0) 0 $ms $ease))
    $skew.BeginAnimation([System.Windows.Media.SkewTransform]::AngleYProperty, (New-Anim (Pick $spec 'j' 0) 0 $ms $ease))
    if ($spec.ContainsKey('pop')) { Start-ScalePop ([double]$spec['pop']) ([double]$spec['peak']) $ms }
    if ($spec.ContainsKey('liq')) { try { Start-LiquidText ([string]$spec['liq']) $speed } catch { Write-Log "liquid: $_ $($_.ScriptStackTrace)" } }
    # the blur shader is attached only while the entry animation really blurs the line
    $blurFrom = Pick $spec 'b' 0
    if ($blurFrom -gt 0.05) {
        $blurMs = [int](500 / $speed)
        $stage.Effect = $blur
        $blur.BeginAnimation([System.Windows.Media.Effects.BlurEffect]::RadiusProperty, (New-Anim $blurFrom 0 $blurMs))
        $script:blurEnd = $script:uptime.ElapsedMilliseconds + $blurMs + 150
    } else {
        $blur.BeginAnimation([System.Windows.Media.Effects.BlurEffect]::RadiusProperty, $null)
        $stage.Effect = $null
        $script:blurEnd = 0
    }
    $ox = if ($spec.ContainsKey('ox')) { $spec['ox'] } else { 0.5 }
    $oy = if ($spec.ContainsKey('oy')) { $spec['oy'] } else { 0.5 }
    $stage.RenderTransformOrigin = New-Object System.Windows.Point($ox, $oy)
    Start-Depth $spec $ms $ease
    try { Start-Pic $text $spec $ms $ease } catch { Write-Log "gambar: $_ $($_.ScriptStackTrace)" }
    Move-Spot
    Start-Burst
    if ($script:editing) { try { Update-ScenePad } catch { Write-Log "scene pad: $_" } }
}
# letter animations, driven by the 50 ms timer
function Get-Noise([string]$text, [int]$solved, [string]$noise) {
    $chars = $text.ToCharArray()
    for ($i = $solved; $i -lt $chars.Length; $i++) {
        if (-not [char]::IsWhiteSpace($chars[$i])) { $chars[$i] = $noise[$rand.Next($noise.Length)] }
    }
    -join $chars
}
function Update-Decode {
    if ($script:step -le 0) { return }
    $script:step--
    $text = $script:target
    $n = $text.Length
    $done = ($script:steps - $script:step) / $script:steps
    $solved = [int][Math]::Floor($n * $done)
    $last = $script:step -eq 0
    switch ($script:mode) {
        'type'   { Set-Text $text 0 $solved }
        'code' {
            $keys = $script:code.head.Length + $script:code.body.Length
            if ($last) { Set-Text $text } else { Set-Text (Get-CodeFrame $script:code ([int][Math]::Floor($keys * $done))) }
        }
        'typewriter' {
            if ($last) { $script:caret = $false; Set-Text $text } else { Set-Text $text 0 $solved }
        }
        'typepop' {
            # a small pop every time a word is finished
            $crossed = $last
            for ($i = $script:lastSolved; $i -lt $solved -and $i -lt $n; $i++) { if ([char]::IsWhiteSpace($text[$i])) { $crossed = $true; break } }
            $script:lastSolved = $solved
            if ($crossed) { Start-ScalePop 0.93 1.06 240 }
            if ($last) { $script:caret = $false; Set-Text $text } else { Set-Text $text 0 $solved }
        }
        'popwords' {
            $cut = $solved
            while ($cut -lt $n -and -not [char]::IsWhiteSpace($text[$cut])) { $cut++ }
            if ($cut -ne $script:lastCut) { $script:lastCut = $cut; Start-ScalePop $(if ($script:lastSolved -eq 0) { 0.5 } else { 0.8 }) 1.1 320; $script:lastSolved = 1 }
            Set-Text $text 0 $cut
        }
        'right'  { Set-Text $text ($n - $solved) }
        'middle' { $half = [int][Math]::Ceiling($n * $done / 2); $mid = [int]($n / 2); Set-Text $text ($mid - $half) ($mid + $half) }
        'words'  {
            $cut = $solved
            while ($cut -lt $n -and -not [char]::IsWhiteSpace($text[$cut])) { $cut++ }
            Set-Text $text 0 $cut
        }
        'decode' { Set-Text (Get-Noise $text $solved '01{}<>/;=#$+*') }
        'binary' { Set-Text (Get-Noise $text $solved '01') }
        'stars'  { Set-Text (Get-Noise $text $solved '*+.:') }
        'blocks' { Set-Text (Get-Noise $text $solved (-join [char[]](0x2588, 0x2593, 0x2592, 0x2591))) }
        'notes'  { Set-Text (Get-Noise $text $solved (-join [char[]](0x266A, 0x266B, 0x2665, 0x2605))) }
        'dots'   { Set-Text (Get-Noise $text $solved (-join [char[]](0x00B7, 0x2022, 0x25CF))) }
        'digits' { Set-Text (Get-Noise $text $solved '0123456789') }
        'cursor' { Set-Text ($text.Substring(0, $solved) + $(if (-not $last) { [string][char]0x2588 } else { '' }) + $text.Substring($solved)) }
        'backdecode' {
            $chars = (Get-Noise $text 0 '01{}<>/;=#$+*').ToCharArray()
            for ($i = $n - $solved; $i -lt $n; $i++) { $chars[$i] = $text[$i] }
            Set-Text (-join $chars)
        }
        'edges' {
            $chars = (Get-Noise $text 0 '01{}<>/;=#$+*').ToCharArray()
            $half = [int][Math]::Ceiling($n * $done / 2)
            for ($i = 0; $i -lt $n; $i++) { if ($i -lt $half -or $i -ge $n - $half) { $chars[$i] = $text[$i] } }
            Set-Text (-join $chars)
        }
        'reverse' {
            $chars = $text.ToCharArray()
            [Array]::Reverse($chars)
            for ($i = 0; $i -lt $solved; $i++) { $chars[$i] = $text[$i] }
            Set-Text (-join $chars)
        }
        'glitch' {
            if ($last) { Set-Text $text; $jitter.X = 0; $jitter.Y = 0 }
            else {
                $jitter.X = $rand.Next(-18, 19); $jitter.Y = $rand.Next(-5, 6)
                $chars = $text.ToCharArray()
                if ($n -gt 0) { $i = $rand.Next($n); if (-not [char]::IsWhiteSpace($chars[$i])) { $chars[$i] = '#' } }
                Set-Text (-join $chars)
            }
        }
        'wave' {
            $chars = $text.ToCharArray()
            if (-not $last) {
                for ($i = [Math]::Max(0, $solved - 2); $i -lt [Math]::Min($n, $solved + 3); $i++) { $chars[$i] = [char]::ToUpper($chars[$i]) }
            }
            Set-Text (-join $chars)
        }
        'shuffle' {
            $chars = $text.ToCharArray()
            for ($i = $solved; $i -lt $n; $i++) {
                $j = $rand.Next($solved, $n)
                if (-not [char]::IsWhiteSpace($chars[$i]) -and -not [char]::IsWhiteSpace($chars[$j])) { $tmp = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $tmp }
            }
            Set-Text (-join $chars)
        }
        'case' {
            $chars = $text.ToCharArray()
            if (-not $last) {
                for ($i = 0; $i -lt $n; $i++) { if (($i + $script:step) % 2) { $chars[$i] = [char]::ToUpper($chars[$i]) } }
            }
            Set-Text (-join $chars)
        }
        'blink' { if ($script:step % 3 -eq 1) { Set-Text $text 0 0 } else { Set-Text $text } }
        'hex'     { Set-Text (Get-Noise $text $solved '0123456789ABCDEF') }
        'symbols' { Set-Text (Get-Noise $text $solved '!@#$%&?*') }
        'lines'   { Set-Text (Get-Noise $text $solved '|/-\') }
        'alpha'   { Set-Text (Get-Noise $text $solved 'abcdefghijklmnopqrstuvwxyz') }
        'circles' { Set-Text (Get-Noise $text $solved (-join [char[]](0x25CB, 0x25CF, 0x25D0, 0x25D1, 0x25CC))) }
        'arrows'  { Set-Text (Get-Noise $text $solved (-join [char[]](0x2190, 0x2191, 0x2192, 0x2193, 0x2196, 0x2197))) }
        'matrix'  { Set-Text (Get-Noise $text $solved (-join [char[]](0x30A2..0x30C0))) }
        'braille' { Set-Text (Get-Noise $text $solved (-join [char[]](0x2801..0x283F))) }
        'morse'   { Set-Text (Get-Noise $text $solved (-join [char[]](0x00B7, 0x2212))) }
        'rune'    { Set-Text (Get-Noise $text $solved (-join [char[]](0x16A0..0x16C4))) }
        'greek'   { Set-Text (Get-Noise $text $solved (-join [char[]](0x03B1..0x03C9))) }
        'randreveal' {
            # letters appear in a random order (the order is drawn once per line in Show-Line)
            $chars = $text.ToCharArray()
            if (-not $last) {
                $order = $script:order
                $shown = [bool[]]::new($n)
                for ($k = 0; $k -lt $solved -and $k -lt $order.Count; $k++) { $shown[[int]$order[$k]] = $true }
                for ($i = 0; $i -lt $n; $i++) { if (-not $shown[$i] -and -not [char]::IsWhiteSpace($chars[$i])) { $chars[$i] = [char]0x00B7 } }
            }
            Set-Text (-join $chars)
        }
    }
}
# with a highlight on, the preview "sings" the line so the highlight and the hopping letters can be seen
$script:previewP = 0.0
$script:previewTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:previewTimer.Interval = [TimeSpan]::FromMilliseconds(130)
$script:previewTimer.Add_Tick({
    $script:previewP += 0.04
    if ($script:previewP -ge 0.97) { $script:previewTimer.Stop(); return }
    try { Set-Fill $script:previewP } catch { $script:previewTimer.Stop(); Write-Log "preview: $_" }
})
function Show-Preview {
    $script:quietSince = $script:uptime.ElapsedMilliseconds; Update-Sleep   # a preview wakes the effects
    $script:forcePic = $true
    $script:lineSecs = 4.0
    try { Show-Line 'Contoh animasi lirik kamu di layar' 'baris berikutnya' } finally { $script:forcePic = $false }
    if ([int]$cfg.hiMode -gt 0) { $script:previewP = 0.0; Set-Fill 0.0; $script:previewTimer.Start() } else { Set-Fill 0.6 }
}

# preview with a collage animation (the chosen animation is used when it already is a collage)
function Show-CollagePreview {
    $index = [Array]::IndexOf($animNames, [string]$cfg.anim)
    if ($index -lt 0 -or -not ($anims[$index].ContainsKey('collage') -or $anims[$index].ContainsKey('ig') -or $anims[$index].ContainsKey('vs'))) { $script:forceAnim = 'Kolase variatif' }
    try { Show-Preview } finally { $script:forceAnim = $null }
}
$script:forceAnim = $null
function Set-Fill([double]$p) {
    $script:progress = [Math]::Max([double]0, [Math]::Min([double]1, $p))
    # the sung part only changes when the highlight reaches the next letter
    $filled = [int][Math]::Round($script:progress * $script:display.Length)
    if ($filled -eq $script:lastFill) { return }
    $script:lastFill = $filled
    Render-Text
}

# ---------- Picture shown together with the lyric ----------
# source: 0 album cover, 1 files of the "images" folder in order, 2 files of the "images" folder at random
# layout: 0 left of the text, 1 right of the text, 2 above the text, 3 big and dim behind the text
$picSources = 'Sampul album', 'Folder "images" (berurutan)', 'Folder "images" (acak)'
$picLayouts = 'Di kiri lirik', 'Di kanan lirik', 'Di atas lirik', 'Latar belakang lirik'
$picShapes = 'Kotak bulat', 'Lingkaran', 'Kotak tajam'
$picMotions = 'Diam', 'Melayang', 'Denyut', 'Ayun', 'Putar terus', 'Detak cepat'
# the same keys as the lyric animations (x y = start offset, sx sy = start scale, r = rotation, k j = skew)
$picStyles = @(
    @{ name = 'Sama dengan animasi lirik' },
    @{ name = 'Pop'; sx = 0.2; sy = 0.2; ease = 'back' },
    @{ name = 'Luncur dari kiri'; x = -280; ease = 'back' },
    @{ name = 'Luncur dari kanan'; x = 280; ease = 'back' },
    @{ name = 'Naik'; y = 90; ease = 'back' },
    @{ name = 'Turun'; y = -90; ease = 'back' },
    @{ name = 'Jatuh memantul'; y = -190; ease = 'bounce' },
    @{ name = 'Putar masuk'; r = -200; sx = 0.1; sy = 0.1; ease = 'back' },
    @{ name = 'Flip'; sx = 0.02; ease = 'back' },
    @{ name = 'Flip vertikal'; sy = 0.02; ease = 'back' },
    @{ name = 'Zoom besar'; sx = 3; sy = 3 },
    @{ name = 'Karet'; sx = 0.3; sy = 0.3; ease = 'elastic' },
    @{ name = 'Salto'; r = 360; y = 70; ease = 'back' },
    @{ name = 'Pegas'; y = 130; sx = 0.6; sy = 1.5; ease = 'elastic' },
    @{ name = 'Pusaran'; r = -540; sx = 0.05; sy = 0.05 },
    @{ name = 'Miring masuk'; x = -200; r = -25; ease = 'bounce' },
    @{ name = 'Gepeng'; sy = 0.02; ease = 'elastic' },
    @{ name = 'Ledakan'; sx = 0.05; sy = 0.05; ease = 'elastic' },
    @{ name = 'Tirai'; sx = 0.02; ox = 0; ease = 'back' },
    @{ name = 'Jungkir'; sy = -1; r = 20; ease = 'back' }
)
$picShadowFx = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{ RenderingBias = 'Performance'; BlurRadius = 18; ShadowDepth = 3; Opacity = 0.75; Color = [System.Windows.Media.Colors]::Black }
$picPlaceholder = New-Object System.Windows.Media.LinearGradientBrush([System.Windows.Media.Color]::FromRgb(255, 95, 162), [System.Windows.Media.Color]::FromRgb(124, 92, 255), 45)
$picPlaceholder.Freeze()
$colDirs = 'Sesuai animasi', 'Mendatar saja', 'Campur mendatar + tegak', 'Tegak saja'
$colAligns = 'Sesuai animasi', 'Tengah', 'Kiri / atas', 'Kanan / bawah', 'Acak tiap baris'
$colLists = @{ ColDir = 'colDir'; ColAlign = 'colAlign' }
$picLists = @{ PicSource = 'picSource'; PicLayout = 'picLayout'; PicShape = 'picShape'; PicAnim = 'picAnim'; PicMotion = 'picMotion' }
$script:picFiles = $null; $script:picFilesKey = $null; $script:picFilesAt = 0; $script:picIndex = -1
$script:picCache = @{}
$script:songFolder = ''
$script:artImage = $null
$script:forcePic = $false
$script:picKey = ''
$script:picMotionNow = ''
$script:lastPic = $null

# every picture has its own transforms: idle motion (scale, rotate, move), entry (scale, skew, rotate, move) and a fixed offset beside the text
function New-PicXf($element) {
    $xf = @{
        iz = New-Object System.Windows.Media.ScaleTransform; ir = New-Object System.Windows.Media.RotateTransform; im = New-Object System.Windows.Media.TranslateTransform
        zoom = New-Object System.Windows.Media.ScaleTransform; skew = New-Object System.Windows.Media.SkewTransform
        rot = New-Object System.Windows.Media.RotateTransform; move = New-Object System.Windows.Media.TranslateTransform; off = New-Object System.Windows.Media.TranslateTransform }
    $g = New-Object System.Windows.Media.TransformGroup
    foreach ($k in 'iz', 'ir', 'im', 'zoom', 'skew', 'rot', 'move', 'off') { [void]$g.Children.Add($xf[$k]) }
    $element.RenderTransform = $g
    $xf
}
$picXf = New-PicXf $picEl
$backXf = New-PicXf $picBack

# width of the widest line of the lyric (so the picture can sit right next to the text)
function Measure-LyricWidth([string]$text) {
    if (-not $text -or -not $text.Trim()) { return [double]0 }
    if ($cfg.stack) { $text = $text -replace '\s+', "`n" }
    try {
        $face = New-Object System.Windows.Media.Typeface($main.FontFamily, $main.FontStyle, $main.FontWeight, [System.Windows.FontStretches]::Normal)
        $ft = New-Object System.Windows.Media.FormattedText($text, [System.Globalization.CultureInfo]::CurrentCulture, [System.Windows.FlowDirection]::LeftToRight, $face, [double]$main.FontSize, [System.Windows.Media.Brushes]::White)
        $ft.MaxTextWidth = [Math]::Max(40, [double]$main.Width)
        return [double]$ft.Width * [double]$cfg.textX / 100
    } catch { Write-Log "ukur lirik: $_"; return [double]$main.Width * 0.5 }
}
function Update-PicOffset([string]$text = $script:shownText) {
    $layout = [int]$cfg.picLayout
    $off = 0.0
    if ($layout -le 1) {
        $size = [double]$cfg.picSize
        $half = (Measure-LyricWidth $text) / 2 + $size / 2 + 16
        $limit = ([double]$window.Width - 20) / 2 - $size / 2
        $half = [Math]::Min($half, [Math]::Max(0, $limit))
        $off = if ($layout -eq 0) { -$half } else { $half }
    }
    $picXf.off.X = $off
}
# static look of the picture (size, shape, place); runs again only when one of these settings changed
function Apply-Pic {
    $key = "$($cfg.pic)|$($cfg.picLayout)|$($cfg.picSize)|$($cfg.picShape)|$($cfg.picBorder)|$($cfg.picShadow)|$([int]$window.Height)"
    if ($key -eq $script:picKey) { return }
    $script:picKey = $key
    $layout = [int]$cfg.picLayout
    $size = [double]$cfg.picSize
    $on = [bool]$cfg.pic
    $active = if ($layout -eq 3) { $picBack } else { $picEl }
    $idle = if ($layout -eq 3) { $picEl } else { $picBack }
    $idle.Visibility = 'Collapsed'
    if (-not $on) { $active.Visibility = 'Collapsed' } elseif ($active.Visibility -eq 'Collapsed') { $active.Visibility = 'Hidden' }
    $side = $size
    if ($layout -eq 3) { $side = [Math]::Max(60, [Math]::Min($size * 2.6, [double]$window.Height - 20)) }
    $active.Width = $side; $active.Height = $side
    $active.CornerRadius = switch ([int]$cfg.picShape) { 0 { New-Object System.Windows.CornerRadius($side * 0.18) } 1 { New-Object System.Windows.CornerRadius($side / 2) } default { New-Object System.Windows.CornerRadius(0) } }
    $active.BorderThickness = New-Object System.Windows.Thickness($(if ($cfg.picBorder -and $layout -ne 3) { 2 } else { 0 }))
    $active.Effect = if ($cfg.picShadow -and $layout -ne 3) { $picShadowFx } else { $null }
    if ($layout -le 2) {
        [System.Windows.Controls.Grid]::SetRow($picEl, $(if ($layout -eq 2) { 0 } else { 1 }))
        $picEl.Margin = if ($layout -eq 2) { New-Object System.Windows.Thickness(0, 0, 0, 10) } else { New-Object System.Windows.Thickness(0) }
        # beside the text the row is at least as high as the picture, so the lines above and below are pushed away
        $picRow.RowDefinitions[1].MinHeight = if ($layout -le 1 -and $on) { $size } else { 0 }
    } else { $picRow.RowDefinitions[1].MinHeight = 0 }
}
# files in images\<Artist - Title> if that folder exists, otherwise in images
function Get-PicFiles {
    $now = $script:uptime.ElapsedMilliseconds
    if ($null -ne $script:picFiles -and $script:picFilesKey -ceq $script:songFolder -and ($now - $script:picFilesAt) -lt 20000) { return $script:picFiles }
    $list = @()
    try {
        $base = Join-Path $root 'images'
        $dirs = @()
        if ($script:songFolder) { $dirs += (Join-Path $base $script:songFolder) }
        $dirs += $base
        foreach ($dir in $dirs) {
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
            $list = @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Extension -match '^\.(png|jpe?g|bmp|gif|tiff?)$' } | Sort-Object Name | ForEach-Object { $_.FullName })
            if ($list.Count -gt 0) { break }
        }
    } catch { Write-Log "folder gambar: $_" }
    $script:picFiles = $list; $script:picFilesKey = $script:songFolder; $script:picFilesAt = $now
    $list
}
function Load-PicFile([string]$path) {
    if ($script:picCache.ContainsKey($path)) { return $script:picCache[$path] }
    $bitmap = $null
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $stream = New-Object System.IO.MemoryStream -ArgumentList (, $bytes)
        $bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
        $bitmap.BeginInit()
        $bitmap.CacheOption = 'OnLoad'
        $bitmap.DecodePixelWidth = 512
        $bitmap.StreamSource = $stream
        $bitmap.EndInit()
        $bitmap.Freeze()
        $stream.Dispose()
    } catch { Write-Log "gambar $path : $_"; $bitmap = $null }
    if ($null -ne $bitmap) {
        if ($script:picCache.Count -ge 10) { $script:picCache.Clear() }
        $script:picCache[$path] = $bitmap
    }
    $bitmap
}
# the brush for the next line: a file of the folder, or the album cover when there is no file
function Get-PicBrush {
    $image = $null
    if ([int]$cfg.picSource -ge 1) {
        $files = @(Get-PicFiles)
        if ($files.Count -gt 0) {
            if ([int]$cfg.picSource -eq 2) { $index = $rand.Next($files.Count) }
            else { $script:picIndex = ($script:picIndex + 1) % $files.Count; $index = $script:picIndex }
            $image = Load-PicFile ([string]$files[$index])
        }
    }
    if ($null -eq $image) { $image = $script:artImage }
    if ($null -eq $image) { return $null }
    $brush = New-Object System.Windows.Media.ImageBrush($image)
    $brush.Stretch = 'UniformToFill'
    $brush.Freeze()
    $brush
}
function New-PicAnim([double]$from, [double]$to, [int]$ms, $ease, [int]$delay) {
    $a = New-Anim $from $to $ms $ease
    if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
    $a
}
# the picture comes in together with the lyric: its own entry animation (or the very same one as the lyric)
function Start-Pic([string]$text, $spec, [int]$ms, $ease) {
    if (-not $cfg.pic) { return }
    Apply-Pic
    $layout = [int]$cfg.picLayout
    $el = if ($layout -eq 3) { $picBack } else { $picEl }
    $xf = if ($layout -eq 3) { $backXf } else { $picXf }
    $clean = $text.Trim()
    $blank = (-not $clean) -or ($clean -eq [string][char]0x266A)
    $brush = $null
    if (-not $blank -and -not ($script:isCollage -and $layout -ne 3)) { $brush = Get-PicBrush }
    if ($null -eq $brush -and $script:forcePic -and -not $blank) { $brush = $picPlaceholder }
    $script:lastPic = @{ text = $text; spec = $spec; ms = $ms; ease = $ease }
    if ($null -eq $brush) { $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $el.Visibility = 'Hidden'; return }
    $el.Background = $brush
    Update-PicOffset $text
    $speed = [double]$cfg.speed / 100
    $style = [int]$cfg.picAnim
    if ($style -le 0 -or $style -ge $picStyles.Count) { $s = $spec; $pms = $ms; $pease = $ease }
    else {
        $s = $picStyles[$style]
        $pease = Get-Ease ([string]$s['ease'])
        $pms = [int]($(if ($s['ease']) { 850 } else { 600 }) / $speed)
    }
    $delay = [int]$cfg.picDelay
    $target = [double]$cfg.picAlpha / 100
    if ($layout -eq 3) { $target = $target * 0.45 }
    $ox = if ($s.ContainsKey('ox')) { $s['ox'] } else { 0.5 }
    $oy = if ($s.ContainsKey('oy')) { $s['oy'] } else { 0.5 }
    $el.RenderTransformOrigin = New-Object System.Windows.Point($ox, $oy)
    $el.Opacity = 0
    $el.Visibility = 'Visible'
    $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-PicAnim 0 $target ([int](350 / $speed)) $null $delay))
    $xf.move.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-PicAnim (Pick $s 'x' 0) 0 $pms $pease $delay))
    $xf.move.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-PicAnim (Pick $s 'y' 0) 0 $pms $pease $delay))
    $xf.zoom.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-PicAnim (Pick $s 'sx' 1) 1 $pms $pease $delay))
    $xf.zoom.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-PicAnim (Pick $s 'sy' 1) 1 $pms $pease $delay))
    $xf.rot.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, (New-PicAnim (Pick $s 'r' 0) 0 $pms $pease $delay))
    $xf.skew.BeginAnimation([System.Windows.Media.SkewTransform]::AngleXProperty, (New-PicAnim (Pick $s 'k' 0) 0 $pms $pease $delay))
    $xf.skew.BeginAnimation([System.Windows.Media.SkewTransform]::AngleYProperty, (New-PicAnim (Pick $s 'j' 0) 0 $pms $pease $delay))
}
# the cover often arrives after the first line: show it without waiting for the next line
function Refresh-Pic {
    if (-not $cfg.pic -or $null -eq $script:lastPic) { return }
    $el = if ([int]$cfg.picLayout -eq 3) { $picBack } else { $picEl }
    if ($el.Visibility -eq 'Visible') { return }
    Start-Pic $script:lastPic.text $script:lastPic.spec $script:lastPic.ms $script:lastPic.ease
}
# endless motion of the picture (rests together with the other decorations when no music plays)
function Apply-PicMotion {
    $key = "$($cfg.pic)|$($cfg.picMotion)|$($cfg.motionSpeed)|$($cfg.motionFps)|$($script:fxSleep)"
    if ($key -eq $script:picMotionNow) { return }
    $script:picMotionNow = $key
    $scaleX = [System.Windows.Media.ScaleTransform]::ScaleXProperty
    $scaleY = [System.Windows.Media.ScaleTransform]::ScaleYProperty
    $angle = [System.Windows.Media.RotateTransform]::AngleProperty
    $moveY = [System.Windows.Media.TranslateTransform]::YProperty
    $speed = [Math]::Max(0.2, [double]$cfg.motionSpeed / 100)
    foreach ($xf in $picXf, $backXf) {
        $xf.iz.BeginAnimation($scaleX, $null); $xf.iz.BeginAnimation($scaleY, $null)
        $xf.ir.BeginAnimation($angle, $null); $xf.im.BeginAnimation($moveY, $null)
        if (-not $cfg.pic -or $script:fxSleep) { continue }
        switch ([int]$cfg.picMotion) {
            1 { Start-PingPong $xf.im $moveY (-8) 8 (1.6 / $speed) }
            2 { Start-PingPong $xf.iz $scaleX 1 1.07 (0.5 / $speed); Start-PingPong $xf.iz $scaleY 1 1.07 (0.5 / $speed) }
            3 { Start-PingPong $xf.ir $angle (-6) 6 (1.4 / $speed) }
            4 {
                $spin = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 360, (New-Object System.Windows.Duration([TimeSpan]::FromSeconds(8 / $speed))))
                $spin.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
                [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($spin, [int]$cfg.motionFps)
                $xf.ir.BeginAnimation($angle, $spin)
            }
            5 { Start-PingPong $xf.iz $scaleX 1 1.14 (0.22 / $speed); Start-PingPong $xf.iz $scaleY 1 1.14 (0.22 / $speed) }
        }
    }
}

# ---------- Lyric colour that follows the song ----------
$script:songColor = $null
function Convert-RgbHex([double]$r, [double]$g, [double]$b) {
    '#FF{0:X2}{1:X2}{2:X2}' -f [int][Math]::Max(0, [Math]::Min(255, $r)), [int][Math]::Max(0, [Math]::Min(255, $g)), [int][Math]::Max(0, [Math]::Min(255, $b))
}
# a bright, readable colour made from the hue (and a little of the saturation) of the song
function Get-SongHex([double]$hue, [double]$sat) {
    $sat = [Math]::Max(0.4, [Math]::Min(0.85, $sat))
    $rgb = [Native]::HsvToRgb($hue, $sat, 1.0)
    Convert-RgbHex $rgb[0] $rgb[1] $rgb[2]
}
# no cover yet: the hue comes from the title, so the same song always gets the same colour
function Set-SongColorFromTitle([string]$title) {
    $hash = 17
    foreach ($ch in $title.ToCharArray()) { $hash = ($hash * 31 + [int]$ch) % 360007 }
    $script:songColor = Get-SongHex ($hash % 360) 0.55
    if ($cfg.autoColor) { Apply-Colors }
}
# the strongest colour of the album cover (a 24 x 24 copy of it is scanned, grey pixels count very little)
function Set-SongColorFromImage($image) {
    $scale = New-Object System.Windows.Media.TransformedBitmap($image, (New-Object System.Windows.Media.ScaleTransform((24.0 / $image.PixelWidth), (24.0 / $image.PixelHeight))))
    $small = New-Object System.Windows.Media.Imaging.FormatConvertedBitmap($scale, [System.Windows.Media.PixelFormats]::Bgra32, $null, 0)
    $w = $small.PixelWidth; $h = $small.PixelHeight
    $pixels = New-Object 'byte[]' ($w * $h * 4)
    $small.CopyPixels($pixels, $w * 4, 0)
    $weight = New-Object 'double[]' 12
    $sumSat = New-Object 'double[]' 12
    for ($i = 0; $i -lt $w * $h; $i++) {
        $hsv = [Native]::RgbToHsv($pixels[$i * 4 + 2], $pixels[$i * 4 + 1], $pixels[$i * 4])
        if ($hsv[1] -lt 0.2 -or $hsv[2] -lt 0.2) { continue }
        $bin = [int][Math]::Floor($hsv[0] / 30) % 12
        $power = $hsv[1] * $hsv[2]
        $weight[$bin] += $power
        $sumSat[$bin] += $hsv[1] * $power
    }
    $best = 0
    for ($i = 1; $i -lt 12; $i++) { if ($weight[$i] -gt $weight[$best]) { $best = $i } }
    if ($weight[$best] -lt 0.5) { $script:songColor = '#FFFFFFFF' }   # a grey / black and white cover
    else { $script:songColor = Get-SongHex ($best * 30 + 15) ($sumSat[$best] / $weight[$best]) }
    if ($cfg.autoColor) { Apply-Colors }
}

# ---------- Lyrics ----------
$script:lines = @()
$script:times = [double[]]@()
$script:texts = [string[]]@()
$script:lastPos = -1.0
$script:index = -2
$script:idle = $false
$script:songKey = ''
$script:fetch = $null
$script:urls = New-Object System.Collections.Queue
$script:duration = 0.0
$script:basePos = 0.0
$script:playing = $false
$script:clock = [System.Diagnostics.Stopwatch]::StartNew()

function Parse-Lrc([string]$lrc) {
    $result = foreach ($row in ($lrc -split "`n")) {
        $tags = [regex]::Matches($row, '\[(\d+):(\d+(?:\.\d+)?)\]')
        if ($tags.Count -eq 0) { continue }
        $text = ($row -replace '\[[^\]]*\]', '').Trim()
        if (-not $text) { $text = [string][char]0x266A }
        foreach ($t in $tags) {
            [pscustomobject]@{ time = [int]$t.Groups[1].Value * 60 + [double]$t.Groups[2].Value; text = $text }
        }
    }
    @($result | Sort-Object time)
}

function Clean-Song([string]$artist, [string]$title) {
    $title = $title -replace '(?i)\s*[\(\[][^\)\]]*(official|video|lyric|lirik|audio|visuali[sz]er|\bmv\b|remaster)[^\)\]]*[\)\]]', ''
    $title = $title -replace '(?i)\s*\|.*$', ''
    $artist = $artist -replace '(?i)\s*-\s*Topic$', '' -replace '(?i)VEVO$', ''
    # YouTube style "Artist - Title"
    if ($title -match '^(.+?)\s+[-\u2013\u2014]\s+(.+)$') { $artist = $Matches[1]; $title = $Matches[2] }
    @($artist.Trim(), $title.Trim())
}

function Set-Lines($parsed) {
    $script:lines = @($parsed)
    $script:times = [double[]]@($script:lines | ForEach-Object { $_.time })
    $script:texts = [string[]]@($script:lines | ForEach-Object { $_.text })
    $script:index = -2
    $script:lastPos = -1.0
    $script:igHistory.Clear()
    $script:vsHistory.Clear(); $script:vsBase = 0; $script:vsLang = ''
}

$script:web = $null
function Close-Web {
    if ($script:web) {
        try { $script:web.CancelAsync() } catch { }
        try { $script:web.Dispose() } catch { }
        $script:web = $null
    }
}
function Start-NextFetch {
    $script:fetch = $null
    Close-Web
    if ($script:urls.Count -eq 0) { $info.Text = "$($info.Text)  (lirik tidak ditemukan)"; return }
    $script:web = New-Object System.Net.WebClient
    $script:web.Encoding = [System.Text.Encoding]::UTF8
    $script:web.Headers.Add('User-Agent', 'LyricOverlay/1.0')
    $script:fetch = $script:web.DownloadStringTaskAsync([string]$script:urls.Dequeue())
}

function Load-Song([string]$artist, [string]$title) {
    Close-Web
    Set-Lines @(); $script:urls.Clear(); $script:fetch = $null
    $clean = Clean-Song $artist $title
    $a = $clean[0]; $t = $clean[1]
    $script:songFolder = "$a - $t" -replace '[\\/:*?"<>|]', '_'
    $script:picFiles = $null; $script:picIndex = -1
    $info.Text = "$a  -  $t"
    Show-Line $(if ($cfg.showInfo) { $t } else { [string][char]0x266A }) ''
    Set-Fill 1

    # Local file has priority: lyrics\Artist - Title.lrc
    $name = "$a - $t" -replace '[\\/:*?"<>|]', '_'
    $local = Join-Path $root "lyrics\$name.lrc"
    if (Test-Path -LiteralPath $local) {
        Set-Lines (Parse-Lrc (Get-Content -LiteralPath $local -Raw -Encoding UTF8))
        return
    }
    $ea = [uri]::EscapeDataString($a); $et = [uri]::EscapeDataString($t)
    $script:urls.Enqueue("https://lrclib.net/api/search?track_name=$et&artist_name=$ea")
    $script:urls.Enqueue("https://lrclib.net/api/search?q=" + [uri]::EscapeDataString("$a $t"))
    $script:urls.Enqueue("https://lrclib.net/api/search?q=$et")
    Start-NextFetch
}

# picks the synced lyric whose length is closest to the song (within 8 seconds); returns the .lrc text or $null
function Find-Lyrics([string]$text) {
    if ($null -eq $script:json) {
        $script:json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $script:json.MaxJsonLength = [int]::MaxValue
    }
    $best = $null; $bestGap = [double]::MaxValue
    foreach ($row in @($script:json.DeserializeObject($text))) {
        if ($row -isnot [System.Collections.IDictionary]) { continue }
        if (-not $row.ContainsKey('syncedLyrics') -or -not $row['syncedLyrics']) { continue }
        if ($script:duration -gt 0) {
            $length = if ($row.ContainsKey('duration') -and $null -ne $row['duration']) { [double]$row['duration'] } else { 0.0 }
            $gap = [Math]::Abs($length - $script:duration)
            if ($gap -gt 8) { continue }
            if ($gap -lt $bestGap) { $best = $row; $bestGap = $gap }
        } elseif ($null -eq $best) { $best = $row }
    }
    if ($best) { [string]$best['syncedLyrics'] } else { $null }
}
# the original, slower reader - only used if the fast one fails
function Find-LyricsSlow([string]$text) {
    $items = $text | ConvertFrom-Json
    $found = @($items) | Where-Object { $_.syncedLyrics }
    if ($script:duration -gt 0) {
        $found = $found | Where-Object { [Math]::Abs([double]$_.duration - $script:duration) -le 8 } |
            Sort-Object { [Math]::Abs([double]$_.duration - $script:duration) }
    }
    $best = @($found) | Select-Object -First 1
    if ($best) { [string]$best.syncedLyrics } else { $null }
}

# ---------- animation theme that follows the genre ----------
# pattern -> categories and single animations; the first match wins, so specific genres come first
$genreThemes = @(
    @{ match = 'dangdut|koplo|reggae|latin|afro|funk|disco'; font = 'Lobster'; cats = @(); names = @('Pantul', 'Pantul samping', 'Pegas', 'Karet', 'Jeli', 'Pendulum', 'Kata meloncat', 'Gelembung', 'Ombak', 'Ketik pantul') }
    @{ match = 'metal|rock|punk|hardcore|grunge'; font = 'Anton'; cats = @('Energi'); names = @('Hantaman', 'Gempa', 'Ledakan', 'Glitch') }
    @{ match = 'hip.?hop|rap|r&b|r ?n ?b|soul'; font = 'Bangers'; cats = @('Kolase'); names = @('Scale Pop kata', 'Kata meloncat') }
    @{ match = 'electro|dance|edm|house|techno|trance|dubstep'; font = 'Audiowide'; cats = @('3D'); names = @('Glitch', 'Hacker', 'Warp', 'Portal', 'Blok piksel') }
    @{ match = 'jazz|blues|classic|klasik|instrumental|ambient|new age|soundtrack'; font = 'Cardo'; cats = @(); names = @('Lembut', 'Fokus', 'Kabut', 'Typewriter pelan', 'Naik', 'Turun', 'Sinema') }
    @{ match = 'acoustic|akustik|folk|country|singer|indie|alternative'; font = 'Crimson Text'; cats = @(); names = @('Typewriter', 'Typewriter naik', 'Per kata', 'Lembut', 'Naik', 'Daun jatuh', 'Fokus') }
    @{ match = 'pop'; font = 'Righteous'; cats = @(); names = @('Pop', 'Scale Pop', 'Scale Pop lembut', 'Scale Pop kata', 'Naik', 'Geser kiri', 'Geser kanan', 'Detak', 'Pop 3D') }
)
$script:genreKey = ''; $script:osGenre = ''; $script:genrePool = @()
$script:genreWeb = $null; $script:genreTask = $null; $script:fromSong = $false; $script:themeFont = ''
function Set-ThemeFont([string]$name) {
    if ($name -ceq $script:themeFont) { return }
    $script:themeFont = $name
    Apply-Style; Apply-Layout
}

function Set-Genre([string]$genre) {
    if (-not $genre) { return $false }
    foreach ($theme in $genreThemes) {
        if ($genre -notmatch $theme.match) { continue }
        $pool = @(foreach ($c in $theme.cats) { $library[$c] | ForEach-Object { $_.name } }) + $theme.names
        $script:genrePool = @($pool | Where-Object { $animNames -contains $_ })
        $info.Text = "$($info.Text)  |  $genre"
        Set-ThemeFont $theme.font
        return $true
    }
    $false
}
function Update-Genre {
    if (-not ($cfg.genreAuto -or $cfg.genreFont)) { $script:genreKey = ''; $script:genrePool = @(); Set-ThemeFont ''; return }
    $key = [string]$script:songKey
    if ($key -cne $script:genreKey) {
        $script:genreKey = $key; $script:genrePool = @(); $script:genreTask = $null
        Set-ThemeFont ''
        if ($script:genreWeb) { try { $script:genreWeb.CancelAsync(); $script:genreWeb.Dispose() } catch { }; $script:genreWeb = $null }
        if (-not $key -or (Set-Genre $script:osGenre)) { return }
        $artist, $title = $key -split '\|', 2
        $clean = Clean-Song $artist $title
        $script:genreWeb = New-Object System.Net.WebClient
        $script:genreWeb.Encoding = [System.Text.Encoding]::UTF8
        $term = [uri]::EscapeDataString("$($clean[0]) $($clean[1])")
        $script:genreTask = $script:genreWeb.DownloadStringTaskAsync("https://itunes.apple.com/search?entity=song&limit=1&country=ID&term=$term")
        return
    }
    $task = $script:genreTask
    if ($null -eq $task -or -not $task.IsCompleted) { return }
    $script:genreTask = $null
    if ($task.IsFaulted -or $task.IsCanceled) { return }
    $hit = @(($task.Result | ConvertFrom-Json).results)[0]
    if ($hit) { [void](Set-Genre ([string]$hit.primaryGenreName)) }
}

function Receive-Lyrics {
    $task = $script:fetch
    if ($null -eq $task -or -not $task.IsCompleted) { return }
    # take the finished download, so it is never handled twice
    $script:fetch = $null
    Close-Web
    if ($task.IsFaulted -or $task.IsCanceled) {
        if ($task.IsFaulted) { Write-Log "fetch: $($task.Exception.InnerException.Message)" }
        Start-NextFetch; return
    }
    $found = $null
    try { $found = Find-Lyrics $task.Result }
    catch {
        Write-Log "lyrics reader: $_"
        try { $found = Find-LyricsSlow $task.Result } catch { Write-Log "lyrics reader (slow): $_" }
    }
    if ($found) {
        $script:urls.Clear()
        Set-Lines (Parse-Lrc $found)
        Schedule-Trim
    } else { Start-NextFetch }
}

$asStream = [System.IO.WindowsRuntimeStreamExtensions].GetMethod('AsStreamForRead', [type[]]@([Windows.Storage.Streams.IInputStream]))
$script:artTries = 0
$script:session = $null

function Clear-Art {
    $script:artImage = $null
    $script:songColor = $null
    $cardUi.Art.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString('#FF2A2633'))
    $cardUi.ArtIcon.Visibility = 'Visible'
    $cardUi.Label.Fill = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString('#FF6A4C93'))
}
function Load-Art($thumbnail) {
    try {
        $ras = Await ($thumbnail.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
        $netStream = $asStream.Invoke($null, @($ras))
        $memory = New-Object System.IO.MemoryStream
        $netStream.CopyTo($memory)
        $netStream.Dispose()
        $memory.Position = 0
        $image = New-Object System.Windows.Media.Imaging.BitmapImage
        $image.BeginInit()
        $image.CacheOption = 'OnLoad'
        $image.DecodePixelWidth = 384
        $image.StreamSource = $memory
        $image.EndInit()
        $image.Freeze()
        $memory.Dispose()
        $fill = New-Object System.Windows.Media.ImageBrush($image)
        $fill.Stretch = 'UniformToFill'
        $fill.Freeze()
        $cardUi.Art.Background = $fill
        $cardUi.Label.Fill = $fill
        $cardUi.ArtIcon.Visibility = 'Collapsed'
        $script:artImage = $image
        $script:artTries = 0
        try { Refresh-Pic } catch { Write-Log "gambar sampul: $_" }
        try { Set-SongColorFromImage $image } catch { Write-Log "warna sampul: $_" }
    } catch { Write-Log "cover: $_" }
}
function Format-Time([double]$sec) {
    $t = [TimeSpan]::FromSeconds([Math]::Max(0, $sec))
    '{0}:{1:00}' -f [int][Math]::Floor($t.TotalMinutes), $t.Seconds
}
$script:spinKey = ''
$cardUi.Disc.CacheMode = New-Object System.Windows.Media.BitmapCache -ArgumentList 2.0
function Update-Disc {
    $key = "$($cfg.vinyl)|$($script:playing)|$($cfg.discSpeed)|$($cfg.motionFps)"
    if ($key -eq $script:spinKey) { return }
    $script:spinKey = $key
    $cardUi.Disc.Visibility = if ($cfg.vinyl) { 'Visible' } else { 'Collapsed' }
    $cardUi.Arm.Visibility = $cardUi.Disc.Visibility
    $cardUi.Art.Visibility = if ($cfg.vinyl) { 'Collapsed' } else { 'Visible' }
    # the needle moves off the record while paused
    $cardUi.Arm.RenderTransform = New-Object System.Windows.Media.RotateTransform($(if ($script:playing) { 0 } else { -22 }), 90, 4)
    $spin = $cardUi.Disc.RenderTransform
    $property = [System.Windows.Media.RotateTransform]::AngleProperty
    $now = $spin.Angle % 360
    $spin.BeginAnimation($property, $null)
    $spin.Angle = $now
    if ($cfg.vinyl -and $script:playing) {
        $seconds = 4 * 100 / [double]$cfg.discSpeed
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation($now, ($now + 360), (New-Object System.Windows.Duration([TimeSpan]::FromSeconds($seconds))))
        $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, [Math]::Max(15, [Math]::Min(30, [int]$cfg.motionFps)))
        $spin.BeginAnimation($property, $a)
    }
}
$script:cardBar = -1.0; $script:cardSec = -1; $script:cardDur = -1; $script:cardState = $null
function Update-Card {
    Update-Disc
    $pos = $script:basePos
    if ($script:playing) { $pos += $script:clock.Elapsed.TotalSeconds }
    if ($script:songKey -eq '' -or $script:duration -le 0) { $pos = 0; $ratio = 0 }
    else { $pos = [Math]::Min($pos, $script:duration); $ratio = $pos / $script:duration }
    $bar = [Math]::Round($script:cardBarW * [Math]::Max(0, [Math]::Min(1, $ratio)) * 2) / 2
    if ($bar -ne $script:cardBar) { $script:cardBar = $bar; $cardUi.Bar.Width = $bar }
    $sec = [int][Math]::Floor($pos); $dur = [int][Math]::Floor($script:duration)
    if ($sec -ne $script:cardSec -or $dur -ne $script:cardDur) {
        $script:cardSec = $sec; $script:cardDur = $dur
        $cardUi.Time.Text = "$(Format-Time $pos) / $(Format-Time $script:duration)"
    }
    if ($script:playing -ne $script:cardState) {
        $script:cardState = $script:playing
        $cardUi.Play.Content = [string][char]$(if ($script:playing) { 0xE769 } else { 0xE768 })
    }
}

function Update-Media {
    $session = $manager.GetCurrentSession()
    $script:session = $session
    if ($null -eq $session) {
        $script:playing = $false
        if ($script:songKey -ne '') {
            $script:songKey = ''; Set-Lines @(); Close-Web; $script:fetch = $null; $script:duration = 0.0
            $cardUi.Title.Text = 'Belum ada musik'; $cardUi.Artist.Text = 'Putar lagu dulu'; Clear-Art
        }
        if (-not $script:idle) {
            $script:idle = $true
            $info.Text = 'LyricOverlay'; Show-Line 'Putar musik untuk menampilkan lirik' 'Ctrl+Alt+O pengaturan  |  Ctrl+Alt+Q keluar'; Set-Fill 1
        }
        return
    }
    $script:idle = $false
    $props = Await ($session.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
    if (-not $props.Title) { return }
    $tl = $session.GetTimelineProperties()
    $script:playing = ([string]$session.GetPlaybackInfo().PlaybackStatus) -eq 'Playing'
    $script:duration = $tl.EndTime.TotalSeconds
    $pos = $tl.Position.TotalSeconds
    if ($script:playing -and $tl.LastUpdatedTime.Year -gt 2000) {
        $age = ([DateTimeOffset]::Now - $tl.LastUpdatedTime).TotalSeconds
        if ($age -gt 0 -and $age -lt 7200) { $pos += $age }
    }
    $script:basePos = $pos
    $script:clock.Restart()

    $key = "$($props.Artist)|$($props.Title)"
    $script:osGenre = try { @($props.Genres) -join ', ' } catch { '' }
    if ($key -ne $script:songKey) {
        $script:songKey = $key
        $cardUi.Title.Text = $props.Title
        $cardUi.Artist.Text = $props.Artist
        Clear-Art
        try { Set-SongColorFromTitle ([string]$props.Title) } catch { Write-Log "warna judul: $_" }
        $script:artTries = 8
        Load-Song $props.Artist $props.Title
    }
    # the cover often arrives a moment after the title
    if ($script:artTries -gt 0) {
        $script:artTries--
        if ($props.Thumbnail) { Load-Art $props.Thumbnail }
    }
}

function Update-Lyric {
    $times = $script:times
    $count = $times.Length
    if ($count -eq 0) { return }
    # nothing to draw while the lyric window is hidden; the line is shown again when it comes back
    if (-not $window.IsVisible) { $script:index = -2; return }
    $pos = $script:basePos + [double]$cfg.offset
    if ($script:playing) { $pos += $script:clock.Elapsed.TotalSeconds }
    # paused: the position does not move, so there is nothing new to draw
    if ($script:index -ne -2 -and $pos -eq $script:lastPos) { return }
    $script:lastPos = $pos
    # continue from the current line; start over only after a jump backwards
    $i = $script:index
    if ($i -lt -1) { $i = -1 }
    elseif ($i -ge 0 -and $times[$i] -gt $pos) { $i = -1 }
    while ($i + 1 -lt $count -and $times[$i + 1] -le $pos) { $i++ }
    if ($i -ne $script:index) {
        $script:index = $i
        $current = if ($i -ge 0) { $script:texts[$i] } else { [string][char]0x266A }
        $following = if ($i + 1 -lt $count) { $script:texts[$i + 1] } else { '' }
        $script:fromSong = $true
        $script:lineSecs = if ($i -ge 0 -and $i + 1 -lt $count) { [Math]::Max(1.0, $times[$i + 1] - $times[$i]) } else { 4.0 }
        try { Show-Line $current $following } finally { $script:fromSong = $false }
    }
    if ($i -ge 0) {
        $start = $times[$i]
        $end = if ($i + 1 -lt $count) { $times[$i + 1] } else { $start + 5 }
        $span = [Math]::Max(0.5, [Math]::Min(6, ($end - $start) * 0.9))
        Set-Fill (($pos - $start) / $span)
    }
}

# ---------- Click-through ----------
$handle = (New-Object System.Windows.Interop.WindowInteropHelper($window)).EnsureHandle()
$cardHandle = (New-Object System.Windows.Interop.WindowInteropHelper($card)).EnsureHandle()
function Set-WindowMode($h, [bool]$through, [bool]$noActivate) {
    # base: WS_EX_TOOLWINDOW | WS_EX_LAYERED
    $ex = [Native]::GetWindowLong($h, -20) -bor 0x80 -bor 0x80000
    $ex = $ex -band (-bnot (0x20 -bor 0x08000000))
    if ($through) { $ex = $ex -bor 0x20 }
    if ($noActivate) { $ex = $ex -bor 0x08000000 }
    [void][Native]::SetWindowLong($h, -20, $ex)
}
function Apply-Mode {
    if ($script:editing) {
        Set-WindowMode $handle $false $false
        Set-WindowMode $cardHandle $false $false
        $editFrame.Visibility = 'Visible'
        $editBack.Visibility = 'Visible'
        $accent = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $cfg.uiAccent)
        $window.Resources['EditAccent'] = $accent.PSObject.BaseObject
        # a nearly solid background makes the whole lyric area draggable
        $rootGrid.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString('#55000000'))
    } else {
        Set-WindowMode $handle $true $true
        Set-WindowMode $cardHandle (-not $cfg.cardClick) $true
        $editFrame.Visibility = 'Collapsed'
        $editBack.Visibility = 'Collapsed'
        $rootGrid.Background = $null
    }
}
# ---------- Soft arrows that show where the lyric is travelling ----------
# a separate click-through window that covers only the path from the old place to the new one
[xml]$laneXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True"
        ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" Width="200" Height="200">
  <Canvas x:Name="Lane" IsHitTestVisible="False"/>
</Window>
"@
$pathWin = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $laneXaml))
$lane = $pathWin.FindName('Lane')
$pathHandle = (New-Object System.Windows.Interop.WindowInteropHelper($pathWin)).EnsureHandle()
Set-WindowMode $pathHandle $true $true
$script:arrowTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:arrowTimer.Add_Tick({ $script:arrowTimer.Stop(); try { Hide-Arrows } catch { Write-Log "arrows: $_" } })
function Hide-Arrows {
    $pathWin.Hide()
    $lane.Children.Clear()
    $lane.Effect = $null
}
function Stop-Arrows {
    $script:arrowTimer.Stop()
    if ($pathWin.IsVisible) { Hide-Arrows }
}
# opacity 0 -> peak -> 0
function New-Wave([double]$peak, [int]$ms, [int]$delay) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    $times = 0.0, 0.35, 1.0
    $values = 0.0, $peak, 0.0
    for ($i = 0; $i -lt 3; $i++) {
        $time = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms * $times[$i]))
        $frame = New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame($values[$i], $time)
        $frame.EasingFunction = New-Object System.Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
        [void]$a.KeyFrames.Add($frame)
    }
    $a
}
function Start-Arrows([double]$fromX, [double]$fromY, [double]$toX, [double]$toY, [int]$ms) {
    if (-not $cfg.arrows -or $script:editing) { return }
    $sx = $fromX + $window.Width / 2; $sy = $fromY + $window.Height / 2
    $ex = $toX + $window.Width / 2; $ey = $toY + $window.Height / 2
    $dx = $ex - $sx; $dy = $ey - $sy
    $dist = [Math]::Sqrt($dx * $dx + $dy * $dy)
    if ($dist -lt 40) { return }
    $pad = 60.0
    $left = [Math]::Min($sx, $ex) - $pad; $top = [Math]::Min($sy, $ey) - $pad
    $pathWin.Left = $left; $pathWin.Top = $top
    $pathWin.Width = [Math]::Abs($dx) + 2 * $pad; $pathWin.Height = [Math]::Abs($dy) + 2 * $pad
    $lane.Children.Clear()
    $color = $fxBrush.Color
    $brush = New-Object System.Windows.Media.SolidColorBrush($color)
    $glow = New-Object System.Windows.Media.Effects.DropShadowEffect
    $glow.RenderingBias = 'Performance'
    $glow.Color = $color; $glow.BlurRadius = 12; $glow.ShadowDepth = 0; $glow.Opacity = 0.9
    $lane.Effect = $glow
    $radians = [Math]::Atan2($dy, $dx)
    $degrees = $radians * 180 / [Math]::PI
    $ux = [Math]::Cos($radians); $uy = [Math]::Sin($radians)
    $startX = $sx - $left; $startY = $sy - $top
    $life = [int][Math]::Max(450, $ms * 0.7)
    $spread = [int][Math]::Max(250, $ms * 0.6)

    # a faint dotted guide line from the old place to the new one
    $dots = New-Object System.Windows.Media.DoubleCollection
    [void]$dots.Add(1.0); [void]$dots.Add(7.0)
    $guide = New-Object System.Windows.Shapes.Line
    $guide.X1 = $startX; $guide.Y1 = $startY; $guide.X2 = $startX + $dx; $guide.Y2 = $startY + $dy
    $guide.Stroke = $brush; $guide.StrokeThickness = 2.5
    $guide.StrokeDashArray = $dots
    $guide.StrokeDashCap = 'Round'
    $guide.Opacity = 0
    [void]$lane.Children.Add($guide)
    $guide.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Wave 0.35 ($life + $spread) 0))

    # chevrons flow one after another towards the destination
    $count = [Math]::Max(3, [Math]::Min(11, [int][Math]::Round($dist / 80)))
    for ($i = 0; $i -lt $count; $i++) {
        $t = 0.1 + 0.8 * $i / [Math]::Max(1, $count - 1)
        $delay = [int]($spread * $i / [Math]::Max(1, $count - 1))
        $chevron = New-Object System.Windows.Shapes.Path
        $chevron.Data = [System.Windows.Media.Geometry]::Parse('M-7,-11 L7,0 L-7,11')
        $chevron.Stroke = $brush
        $chevron.StrokeThickness = 3.2
        $chevron.StrokeStartLineCap = 'Round'; $chevron.StrokeEndLineCap = 'Round'; $chevron.StrokeLineJoin = 'Round'
        $chevron.Opacity = 0
        $size = 0.8 + 0.5 * $t
        $scale = New-Object System.Windows.Media.ScaleTransform($size, $size)
        $turn = New-Object System.Windows.Media.RotateTransform($degrees)
        $shift = New-Object System.Windows.Media.TranslateTransform
        $chain = New-Object System.Windows.Media.TransformGroup
        foreach ($part in $scale, $turn, $shift) { $chain.Children.Add($part) }
        $chevron.RenderTransform = $chain
        [System.Windows.Controls.Canvas]::SetLeft($chevron, $startX + $dx * $t)
        [System.Windows.Controls.Canvas]::SetTop($chevron, $startY + $dy * $t)
        [void]$lane.Children.Add($chevron)
        $chevron.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Wave 0.65 $life $delay))
        $driftX = New-Anim (-10 * $ux) (14 * $ux) $life
        $driftY = New-Anim (-10 * $uy) (14 * $uy) $life
        foreach ($drift in $driftX, $driftY) { $drift.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
        $shift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $driftX)
        $shift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $driftY)
    }
    $pathWin.Show()
    # keep the lyric above the arrows
    try { $window.Topmost = $false; $window.Topmost = $true } catch { }
    $script:arrowTimer.Stop()
    $script:arrowTimer.Interval = [TimeSpan]::FromMilliseconds($spread + $life + 300)
    $script:arrowTimer.Start()
}

function Save-Layout {
    $cfg.lyricX = $window.Left; $cfg.lyricY = $window.Top
    $cfg.cardX = $card.Left; $cfg.cardY = $card.Top
    $cfg.width = [int][Math]::Round($window.Width / $screenW * 100)
    $cfg.height = [int][Math]::Round($window.Height / $screenH * 100)
}
$grip = $window.FindName('Grip')
$grip.add_DragDelta({
    param($sender, $e)
    $window.Width = [Math]::Max(140, $window.Width + $e.HorizontalChange)
    $window.Height = [Math]::Max(200, $window.Height + $e.VerticalChange)
    Apply-Layout
    if ($script:scene) { try { Refresh-Scene } catch { Write-Log "scene refresh: $_" } }
})
$grip.add_DragCompleted({
    if ($script:scene) { try { $script:sceneLast = [long]0; Refresh-Scene } catch { Write-Log "scene refresh: $_" } }
})
# ---------- floating toolbar shown while positions are edited ----------
# its own window (owned by the lyric window), so it stays readable however small the lyric area is
$script:editBar = $null
function New-EditBar {
    [xml]$bx = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  SizeToContent="WidthAndHeight" WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
  FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13" Foreground="{DynamicResource Text}">
  <Window.Resources>
$uiStylesBody
  </Window.Resources>
  <Grid Margin="16">
    <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}">
      <Border.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="24" ShadowDepth="4" Direction="270" Opacity="0.5" Color="#FF000000"/></Border.Effect>
    </Border>
    <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}" BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="20,16">
      <StackPanel>
        <DockPanel>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" Margin="28,0,0,0" VerticalAlignment="Center">
            <Button x:Name="Center" Style="{StaticResource GhostButton}" Content="Tengahkan lirik"/>
            <Button x:Name="ResetPos" Style="{StaticResource GhostButton}" Content="Reset" Margin="4,0,0,0"/>
            <Button x:Name="Done" Style="{StaticResource PrimaryButton}" Content="Simpan posisi" Margin="10,0,0,0"/>
          </StackPanel>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Atur posisi" FontSize="16" FontWeight="SemiBold"/>
            <TextBlock x:Name="Size" FontSize="11.5" Foreground="{DynamicResource TextDim}" Margin="0,2,0,0"/>
          </StackPanel>
        </DockPanel>
        <Border Height="1" Background="{DynamicResource Line}" Margin="0,13,0,12"/>
        <StackPanel Orientation="Horizontal">
          <TextBlock Style="{StaticResource NavIcon}" Text="&#xE7C2;" Width="22"/>
          <TextBlock Text="Seret lirik atau kartu untuk memindah" Foreground="{DynamicResource TextDim}" Margin="0,0,22,0"/>
          <TextBlock Style="{StaticResource NavIcon}" Text="&#xE740;" Width="22"/>
          <TextBlock Text="Tarik bulatan sudut untuk mengubah ukuran" Foreground="{DynamicResource TextDim}" Margin="0,0,22,0"/>
          <TextBlock Text="Ctrl+Alt+E = simpan" Foreground="{DynamicResource TextFaint}"/>
        </StackPanel>
        <TextBlock x:Name="SceneTip" Text="Kotak biru (VS Code / Instagram): seret untuk pindah, sudut atau roda mouse untuk ukuran, batang bawah untuk tinggi." Foreground="{DynamicResource TextDim}" Margin="0,8,0,0" Visibility="Collapsed"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
"@
    $bar = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $bx))
    Register-Themed $bar
    $bar.Owner = $window
    $bar.add_MouseLeftButtonDown({ try { $script:editBar.DragMove() } catch { } })
    $bar.FindName('Done').add_Click({ if ($script:editing) { Switch-Edit } })
    $bar.FindName('Center').add_Click({ $window.Left = [Math]::Round(($screenW - $window.Width) / 2) })
    $bar.FindName('ResetPos').add_Click({
        try { Reset-Position; if ($script:scene) { Set-SceneScale; Rebuild-Scene; Update-ScenePad }; Update-EditBar } catch { Write-Log "edit reset: $_" }
    })
    $bar
}
function Update-EditBar {
    if (-not $script:editing -or -not $script:editBar) { return }
    $w = [int][Math]::Round($window.Width / $screenW * 100)
    $h = [int][Math]::Round($window.Height / $screenH * 100)
    $script:editBar.FindName('Size').Text = "Area lirik ${w}% x ${h}% layar"
    $script:editBar.FindName('SceneTip').Visibility = if ($script:scene) { 'Visible' } else { 'Collapsed' }
}
function Show-EditBar([bool]$on) {
    try {
        if (-not $on) { if ($script:editBar) { $script:editBar.Hide() }; return }
        if (-not $script:editBar) { $script:editBar = New-EditBar }
        if (-not $script:editBar.IsVisible) {
            $script:editBar.Show()
            $script:editBar.UpdateLayout()
            $script:editBar.Left = [Math]::Round(($screenW - $script:editBar.ActualWidth) / 2)
            $script:editBar.Top = 12
        }
        Update-EditBar
    } catch { Write-Log "edit bar: $_ $($_.ScriptStackTrace)" }
}
$window.add_SizeChanged({ Update-EditBar })
$window.add_LocationChanged({ Update-EditBar })
function Switch-Edit {
    $script:editing = -not $script:editing
    $script:sceneStatic = $script:editing
    # edit the home position, not wherever the lyric happens to be
    if ($script:editing) { Apply-Position }
    if (-not $script:editing) {
        Save-Layout
        Save-Config
        Sync-Settings
    }
    Apply-Style
    Apply-Mode
    Update-AutoTilt
    Update-SceneEdit
    Show-EditBar $script:editing
    if ($script:settingsWin) { $script:ui.Edit.Content = if ($script:editing) { 'Kunci posisi (simpan)' } else { 'Atur posisi dan ukuran' } }
}
$window.add_MouseLeftButtonDown({ if ($script:editing) { $window.DragMove() } })
$card.add_MouseLeftButtonDown({ if ($script:editing) { $card.DragMove() } })

# ---------- Settings window ----------
[xml]$setXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="LyricOverlay" Width="1040" Height="760" ResizeMode="CanMinimize"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13"
        Foreground="{DynamicResource Text}">
  <Window.Resources>
$uiStylesBody
  </Window.Resources>
  <Grid Margin="16">
    <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}">
      <Border.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="24" ShadowDepth="4" Direction="270" Opacity="0.5" Color="#FF000000"/></Border.Effect>
    </Border>
    <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}" BorderBrush="{DynamicResource Line}" BorderThickness="1">
    <DockPanel>
      <Grid x:Name="TitleBar" DockPanel.Dock="Top" Background="Transparent" Height="60">
        <StackPanel Orientation="Horizontal" Margin="22,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
          <Border Width="34" Height="34" CornerRadius="{DynamicResource RadSm}" Background="{DynamicResource Accent}">
            <TextBlock Text="&#xE8D6;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="17" Foreground="{DynamicResource AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <StackPanel Margin="12,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="LyricOverlay" FontSize="15" FontWeight="SemiBold"/>
            <TextBlock Text="Lirik sinematik di atas game kamu" FontSize="11.5" Foreground="{DynamicResource TextDim}"/>
          </StackPanel>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,14,0">
          <Button x:Name="Minimize" Style="{StaticResource WinButton}" Content="&#xE921;" Margin="0,0,4,0"/>
          <Button x:Name="CloseWin" Style="{StaticResource CloseButton}" Content="&#xE8BB;"/>
        </StackPanel>
      </Grid>
      <Border DockPanel.Dock="Bottom" BorderBrush="{DynamicResource Line}" BorderThickness="0,1,0,0" Padding="22,13">
        <DockPanel>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
            <Button x:Name="Reset" Style="{StaticResource GhostButton}" Content="Reset posisi"/>
            <Button x:Name="PngTuber" Style="{StaticResource GhostButton}" Content="PNGTuber" Margin="4,0,0,0"/>
            <Button x:Name="Edit" Content="Atur posisi dan ukuran" Margin="10,0,0,0"/>
            <Button x:Name="Preview" Style="{StaticResource PrimaryButton}" Content="Coba animasi" Margin="10,0,0,0"/>
          </StackPanel>
          <TextBlock x:Name="HotkeyHint" Text="" FontSize="12" Foreground="{DynamicResource TextFaint}" VerticalAlignment="Center"/>
        </DockPanel>
      </Border>
      <Border BorderBrush="{DynamicResource Line}" BorderThickness="0,1,0,0">
      <Grid>
    <TabControl x:Name="Nav" TabStripPlacement="Left">
      <TabItem Header="LIRIK" Style="{StaticResource NavSection}"/>
      <TabItem IsSelected="True">
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE768;" Style="{StaticResource NavIcon}"/><TextBlock Text="Animasi" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Animasi"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Pilih cara lirik muncul di layar."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Mode" Style="{StaticResource Head}"/>
          <ListBox x:Name="Mode"/>
          <CheckBox x:Name="GenreAuto" Content="Animasi ikut genre lagu"/>
          <CheckBox x:Name="GenreFont" Content="Font ikut genre lagu"/>
          <TextBlock Text="Saat menyala, pilihan di atas diganti animasi yang cocok dengan genre. Genre dicari di iTunes (judul dan penyanyi dikirim ke Apple). Kalau tidak ketemu, pilihanmu tetap dipakai." TextWrapping="Wrap" Style="{StaticResource Hint}" Margin="0,4,0,0"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Kategori" Style="{StaticResource Head}"/>
          <TextBlock Text="Cari nama animasi:" Margin="0,0,0,4"/>
          <TextBox x:Name="Search" Margin="0,0,0,8"/>
          <ListBox x:Name="Category"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Pilih animasi" Style="{StaticResource Head}"/>
          <ListBox x:Name="Anim" MaxHeight="230" ScrollViewer.VerticalScrollBarVisibility="Auto">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3" VerticalAlignment="Top"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Atur animasi" Style="{StaticResource Head}"/>
          <TextBlock x:Name="StrengthText" Margin="0,10,0,0"/>
          <Slider x:Name="Strength" Minimum="20" Maximum="200" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="SpeedText" Margin="0,10,0,0"/>
          <Slider x:Name="Speed" Minimum="50" Maximum="250" TickFrequency="10" IsSnapToTickEnabled="True"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Instagram dan VS Code (dipakai animasi kategori Instagram dan VS Code)" Style="{StaticResource Head}"/>
          <TextBlock x:Name="IgHeightText" Margin="0,4,0,0"/>
          <Slider x:Name="IgHeight" Minimum="80" Maximum="700" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="IgSizeText" Margin="0,10,0,0"/>
          <Slider x:Name="IgSize" Minimum="40" Maximum="250" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Atur dengan menarik di layar" Margin="0,14,0,4" FontWeight="SemiBold"/>
          <WrapPanel>
            <Button x:Name="SceneVs" Content="Atur VS Code di layar" Margin="0,0,8,8" Padding="12,6"/>
            <Button x:Name="SceneIg" Content="Atur Instagram di layar" Margin="0,0,8,8" Padding="12,6"/>
            <Button x:Name="SceneFull" Content="Area lirik layar penuh" Margin="0,0,8,8" Padding="12,6"/>
            <Button x:Name="SceneReset" Content="Reset posisi dan ukuran" Margin="0,0,8,8" Padding="12,6"/>
          </WrapPanel>
          <TextBlock Text="Tombol di atas membuka mode atur posisi dengan contoh jendela. Kotak biru: tarik di dalamnya untuk memindah jendela, tarik bulatan sudut atau putar roda mouse untuk mengubah ukuran, tarik batang di bawah untuk mengubah tinggi (jumlah baris). Tekan Ctrl+Alt+E atau tombol Kunci posisi untuk menyimpan. Supaya bebas digeser ke mana saja, pakai Area lirik layar penuh." Margin="0,2,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          <TextBlock Text="Efek liquid (dipakai animasi VS Code liquid dan Instagram liquid di kategori Liquid)" Margin="0,16,0,0" FontWeight="SemiBold"/>
          <CheckBox x:Name="LiqBlobs" Content="Gelembung cair melayang di belakang jendela"/>
          <TextBlock x:Name="LiqPowerText" Margin="0,10,0,0"/>
          <Slider x:Name="LiqPower" Minimum="20" Maximum="200" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Komentar sebelumnya tetap tampil dan naik ke atas saat komentar baru masuk, sampai lagu ganti. Di VS Code, tiap baris lirik menjadi satu baris kode baru di bawah baris sebelumnya (editor ikut naik), dan tinggi editor mengikuti slider tinggi ini. Kalau tampilan jadi terlalu kecil, lebarkan atau tinggikan area lirik." Margin="0,8,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Kolase (dipakai animasi kategori Kolase)" Style="{StaticResource Head}"/>
          <CheckBox x:Name="ColSafe" Content="Cegah huruf menumpuk (ruang untuk bayangan dan kemiringan)"/>
          <TextBlock x:Name="ColGapText" Margin="0,10,0,0"/>
          <Slider x:Name="ColGap" Minimum="0" Maximum="300" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="ColSizeText" Margin="0,10,0,0"/>
          <Slider x:Name="ColSize" Minimum="50" Maximum="150" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="ColVarText" Margin="0,10,0,0"/>
          <Slider x:Name="ColVar" Minimum="0" Maximum="200" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Arah kata" Margin="0,12,0,4"/>
          <ListBox x:Name="ColDir">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="2"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock Text="Perataan baris" Margin="0,12,0,4"/>
          <ListBox x:Name="ColAlign">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <Button x:Name="ColTry" HorizontalAlignment="Left" Content="Coba kolase" Margin="0,10,0,0"/>
          <TextBlock Text="Campur = beberapa kata berdiri tegak (vertikal) di satu sisi, sisanya mendatar di baris. Tidak menumpuk: semua kata dihitung ukurannya dulu dan diperkecil otomatis sampai muat. Naikkan jarak kalau masih terasa rapat. Tombol Coba kolase memakai Kolase variatif kalau animasi yang dipilih bukan kolase." Margin="0,8,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE734;" Style="{StaticResource NavIcon}"/><TextBlock Text="Efek huruf" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Efek huruf"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Sorotan dan lompatan untuk huruf yang sedang dinyanyikan."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Highlight huruf (yang sedang dinyanyikan)" Style="{StaticResource Head}"/>
          <ListBox x:Name="HiMode">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="2"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <Button x:Name="HiColor" HorizontalAlignment="Left" Content="Atur warna highlight" Margin="0,8,0,0"/>
          <TextBlock Text="Tombol cepat: Ctrl+Alt+J ganti gaya highlight" Margin="0,8,0,0" TextWrapping="Wrap"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Huruf meloncat (tiap huruf yang dinyanyikan)" Style="{StaticResource Head}"/>
          <ListBox x:Name="JumpStyle">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock x:Name="JumpHeightText" Margin="0,10,0,0"/>
          <Slider x:Name="JumpHeight" Minimum="10" Maximum="200" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="JumpTimeText" Margin="0,10,0,0"/>
          <Slider x:Name="JumpTime" Minimum="150" Maximum="1200" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="JumpScaleText" Margin="0,10,0,0"/>
          <Slider x:Name="JumpScale" Minimum="100" Maximum="250" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <CheckBox x:Name="HiGlow" Content="Cahaya di sekitar huruf yang meloncat"/>
          <TextBlock x:Name="HiGlowSizeText" Margin="0,10,0,0"/>
          <Slider x:Name="HiGlowSize" Minimum="2" Maximum="40" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <Button x:Name="JumpGlowColor" HorizontalAlignment="Left" Content="Atur warna cahaya huruf" Margin="0,8,0,0"/>
          <TextBlock Text="Tombol cepat: Ctrl+Alt+L ganti gaya lompat. Memilih gaya lompat otomatis menyalakan highlight huruf. Lompat tidak dipakai pada animasi Kolase." Margin="0,8,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE805;" Style="{StaticResource NavIcon}"/><TextBlock Text="Gerakan" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Gerakan"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Gerak halus yang berjalan terus selama lirik tampil."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Gerakan saat lirik tampil" Style="{StaticResource Head}"/>
          <ListBox x:Name="Motion">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Atur gerakan" Style="{StaticResource Head}"/>
          <TextBlock x:Name="MotionPowerText" Margin="0,10,0,0"/>
          <Slider x:Name="MotionPower" Minimum="20" Maximum="250" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="MotionSpeedText" Margin="0,10,0,0"/>
          <Slider x:Name="MotionSpeed" Minimum="30" Maximum="250" TickFrequency="10" IsSnapToTickEnabled="True"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE7C2;" Style="{StaticResource NavIcon}"/><TextBlock Text="Pindah lokasi" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Pindah lokasi"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Lirik berpindah tempat setiap beberapa baris."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Pola perpindahan" Style="{StaticResource Head}"/>
          <ListBox x:Name="MoveMode"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Titik yang boleh ditempati (boleh pilih banyak)" Style="{StaticResource Head}"/>
          <ListBox x:Name="Spots" SelectionMode="Multiple" HorizontalContentAlignment="Stretch">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3" Rows="3"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock Text="Dipakai oleh pola Acak, Berurutan, dan Tengah lalu pindah. Perkecil lebar area di tab Ukuran teks agar perpindahan kiri-kanan lebih terasa." TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Kecepatan" Style="{StaticResource Head}"/>
          <TextBlock x:Name="MoveEveryText" Margin="0,10,0,0"/>
          <Slider x:Name="MoveEvery" Minimum="1" Maximum="8" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="MoveTimeText" Margin="0,10,0,0"/>
          <Slider x:Name="MoveTime" Minimum="0" Maximum="2000" TickFrequency="100" IsSnapToTickEnabled="True"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Efek saat berpindah" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Arrows" Content="Panah halus menunjukkan arah perpindahan"/>
          <CheckBox x:Name="AutoPersp"><TextBlock Text="Perspektif otomatis (miring mengikuti posisi dan arah gerak)" TextWrapping="Wrap"/></CheckBox>
          <TextBlock x:Name="AutoPerspPowerText" Margin="0,10,0,0"/>
          <Slider x:Name="AutoPerspPower" Minimum="0" Maximum="200" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Perspektif otomatis hanya aktif kalau pola perpindahan bukan Tetap di tempat." TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE91B;" Style="{StaticResource NavIcon}"/><TextBlock Text="Gambar" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Gambar"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Tampilkan gambar bersama setiap baris lirik."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Gambar bersama lirik" Style="{StaticResource Head}"/>
          <CheckBox x:Name="PicOn" Content="Tampilkan gambar setiap kali lirik muncul"/>
          <TextBlock Text="Gambar masuk dengan animasinya sendiri, bersamaan dengan barisnya. Tombol cepat: Ctrl+Alt+I nyala/mati, Ctrl+Alt+U ganti animasi gambar. Klik &quot;Coba animasi&quot; di bawah untuk melihat hasilnya (kalau belum ada gambar, dipakai gambar contoh)." Margin="0,10,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Sumber gambar" Style="{StaticResource Head}"/>
          <ListBox x:Name="PicSource"/>
          <TextBlock Text="Gambar sendiri: taruh file .png / .jpg / .bmp / .gif di folder &quot;images&quot; (satu folder dengan LyricOverlay.ps1). Mau gambar khusus per lagu? Buat sub-folder images\Nama Artis - Judul Lagu (nama persis seperti di overlay, sama seperti file lirik). Kalau tidak ada gambar, sampul album dipakai." Margin="0,10,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Animasi masuk gambar" Style="{StaticResource Head}"/>
          <ListBox x:Name="PicAnim" MaxHeight="230" ScrollViewer.VerticalScrollBarVisibility="Auto">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3" VerticalAlignment="Top"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock x:Name="PicDelayText" Margin="0,10,0,0"/>
          <Slider x:Name="PicDelay" Minimum="0" Maximum="1000" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Pilihan pertama membuat gambar bergerak persis seperti animasi lirik yang sedang dipakai. Jeda dipakai kalau gambar mau muncul sedikit setelah lirik." Margin="0,6,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Gerak gambar terus-menerus" Style="{StaticResource Head}"/>
          <ListBox x:Name="PicMotion">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Posisi dan bentuk" Style="{StaticResource Head}"/>
          <ListBox x:Name="PicLayout">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="2"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock Text="Bentuk" Margin="0,12,0,4"/>
          <ListBox x:Name="PicShape">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="3"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock x:Name="PicSizeText" Margin="0,10,0,0"/>
          <Slider x:Name="PicSize" Minimum="40" Maximum="400" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="PicAlphaText" Margin="0,10,0,0"/>
          <Slider x:Name="PicAlpha" Minimum="20" Maximum="100" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <CheckBox x:Name="PicBorder" Content="Garis tepi putih"/>
          <CheckBox x:Name="PicShadow" Content="Bayangan di belakang gambar"/>
          <TextBlock Text="Pada posisi Latar belakang, gambar dibuat besar dan redup di belakang teks (tanpa garis tepi dan bayangan). Saat posisi di kiri atau kanan, teks otomatis dipersempit supaya gambar tidak menimpa huruf. Animasi Kolase tidak memakai gambar kecuali posisi Latar belakang." Margin="0,10,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem Header="TEKS" Style="{StaticResource NavSection}"/>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8D2;" Style="{StaticResource NavIcon}"/><TextBlock Text="Font" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Font"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Jenis, ketebalan, dan bayangan huruf."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Pilih font" Style="{StaticResource Head}"/>
          <TextBlock Text="Cari nama font:" Margin="0,0,0,4"/>
          <TextBox x:Name="FontSearch" Margin="0,0,0,8"/>
          <ListBox x:Name="Font" MaxHeight="300" ScrollViewer.VerticalScrollBarVisibility="Auto"/>
          <CheckBox x:Name="Bold" Content="Huruf tebal"/>
          <CheckBox x:Name="Italic" Content="Huruf miring"/>
          <Button x:Name="AddFont" Content="Tambah font..." HorizontalAlignment="Left" Margin="0,14,0,0"/>
          <TextBlock x:Name="FontStatus" Style="{StaticResource Hint}" TextWrapping="Wrap" Margin="0,8,0,0" Text="Pilih file .ttf atau .otf (bisa lebih dari satu). Font langsung bisa dipakai."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Ketebalan huruf" Style="{StaticResource Head}"/>
          <ListBox x:Name="WeightList"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Besar kecil huruf" Style="{StaticResource Head}"/>
          <ListBox x:Name="TextCase"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Bayangan dan cahaya teks" Style="{StaticResource Head}"/>
          <TextBlock x:Name="GlowSizeText" Margin="0,10,0,0"/>
          <Slider x:Name="GlowSize" Minimum="0" Maximum="60" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="GlowPowerText" Margin="0,10,0,0"/>
          <Slider x:Name="GlowPower" Minimum="0" Maximum="100" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <Button x:Name="ShadowColor" HorizontalAlignment="Left" Content="Atur warna bayangan" Margin="0,8,0,0"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8E9;" Style="{StaticResource NavIcon}"/><TextBlock Text="Ukuran teks" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Ukuran teks"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Besar huruf dan luas area lirik."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Huruf" Style="{StaticResource Head}"/>
          <TextBlock x:Name="SizeText" Margin="0,10,0,0"/>
          <Slider x:Name="Size" Minimum="24" Maximum="90" TickFrequency="2" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="TextXText" Margin="0,10,0,0"/>
          <Slider x:Name="TextX" Minimum="40" Maximum="200" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="TextYText" Margin="0,10,0,0"/>
          <Slider x:Name="TextY" Minimum="40" Maximum="250" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="LineGapText" Margin="0,10,0,0"/>
          <Slider x:Name="LineGap" Minimum="70" Maximum="200" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <CheckBox x:Name="Stack" Content="Satu kata per baris (teks menurun)"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Area lirik (persempit agar teks turun ke bawah)" Style="{StaticResource Head}"/>
          <TextBlock x:Name="WidthBarText" Margin="0,10,0,0"/>
          <Slider x:Name="WidthBar" Minimum="8" Maximum="100" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="HeightBarText" Margin="0,10,0,0"/>
          <Slider x:Name="HeightBar" Minimum="20" Maximum="90" TickFrequency="1" IsSnapToTickEnabled="True"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE790;" Style="{StaticResource NavIcon}"/><TextBlock Text="Warna" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Warna"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Warna lirik, efek, dan gradien."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Gaya siap pakai" Style="{StaticResource Head}"/>
          <ListBox x:Name="Style"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Roda warna untuk" Style="{StaticResource Head}"/>
          <ListBox x:Name="Target"/>
          <WrapPanel x:Name="Swatches" Margin="0,6,0,0"/>
          <Grid Margin="0,14,0,0"><Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Canvas x:Name="Wheel" Width="220" Height="220" VerticalAlignment="Top" Background="Transparent" Cursor="Cross">
            <Image x:Name="WheelImage" Width="220" Height="220"/>
            <Ellipse x:Name="Marker" Width="18" Height="18" Stroke="White" StrokeThickness="3" IsHitTestVisible="False"/>
          </Canvas>
          <StackPanel Grid.Column="1" Margin="26,0,0,0">
          <TextBlock Text="Terang / gelap" Margin="0,0,0,0"/>
          <Slider x:Name="Bright" Minimum="0" Maximum="100"/>
          <TextBlock Text="Rona (hue)" Margin="0,6,0,0"/>
          <Slider x:Name="Hue" Minimum="0" Maximum="360"/>
          <TextBlock Text="Kepekatan warna (saturasi)" Margin="0,6,0,0"/>
          <Slider x:Name="Sat" Minimum="0" Maximum="100"/>
          <TextBlock Text="Opasitas warna (transparan - pekat)" Margin="0,6,0,0"/>
          <Slider x:Name="Alpha" Minimum="0" Maximum="100"/>
          <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
            <Border x:Name="Swatch" Width="36" Height="28" CornerRadius="6" Margin="0,0,8,0"/>
            <TextBox x:Name="Hex" Width="100" VerticalContentAlignment="Center" MaxLength="7"/>
            <TextBlock Text="kode warna, lalu Enter" Style="{StaticResource Hint}" VerticalAlignment="Center" Margin="8,0,0,0"/>
          </StackPanel>
          <Button x:Name="ColorReset" HorizontalAlignment="Left" Content="Reset warna ini ke bawaan" Margin="0,12,0,0"/>
          </StackPanel></Grid>
          <CheckBox x:Name="AutoColor" Content="Warna lirik otomatis mengikuti lagu (dari sampul album, atau dari judul)"/>
          <CheckBox x:Name="Rainbow" Content="Warna pelangi bergerak"/>
          <TextBlock Text="Warna kartu dan aplikasi memakai kepekatan sendiri (slider Kepekatan kartu), jadi opasitas warna di sini tidak berpengaruh untuk target kartu dan app. Bayangan teks memakai slider Kekuatan bayangan di tab Font." Margin="0,8,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Warna gradien" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Gradient" Content="Lirik memakai gradien"/>
          <CheckBox x:Name="GradMove" Content="Gradien bergerak"/>
          <TextBlock x:Name="GradAngleText" Margin="0,10,0,0"/>
          <Slider x:Name="GradAngle" Minimum="0" Maximum="360" TickFrequency="15" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Warnanya: pilih Gradien 2 dan Gradien 3 di roda warna. Warna pertama = warna Lirik." TextWrapping="Wrap" Style="{StaticResource Hint}" Margin="0,8,0,0"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE81E;" Style="{StaticResource NavIcon}"/><TextBlock Text="3D &amp; Outline" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="3D &amp; Outline"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Garis tepi, rotasi perspektif, dan kedalaman."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Outline (garis tepi huruf)" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Outline" Content="Pakai outline"/>
          <TextBlock x:Name="OutlineSizeText" Margin="0,10,0,0"/>
          <Slider x:Name="OutlineSize" Minimum="1" Maximum="10" TickFrequency="0.5" IsSnapToTickEnabled="True"/>
          <Button x:Name="OutlineColor" HorizontalAlignment="Left" Content="Atur warna outline" Margin="0,8,0,0"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Rotasi perspektif 3D" Style="{StaticResource Head}"/>
          <TextBlock x:Name="RotXText" Margin="0,10,0,0"/>
          <Slider x:Name="RotX" Minimum="-60" Maximum="60" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="RotYText" Margin="0,10,0,0"/>
          <Slider x:Name="RotY" Minimum="-60" Maximum="60" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="RotZText" Margin="0,10,0,0"/>
          <Slider x:Name="RotZ" Minimum="-45" Maximum="45" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="FovText" Margin="0,10,0,0"/>
          <Slider x:Name="Fov" Minimum="20" Maximum="120" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <WrapPanel>
          <Button Margin="0,0,8,8" x:Name="Tilt1" Content="Seperti gambar (X 5, Y -32, FoV 70)"/>
          <Button Margin="0,0,8,8" x:Name="Tilt2" Content="Gaya piksel hitam seperti gambar"/>
          <Button Margin="0,0,8,8" x:Name="Tilt3" Content="Rebah ke belakang"/>
          <Button Margin="0,0,8,8" x:Name="Tilt0" Content="Reset rotasi"/>
          </WrapPanel>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Tipe teks 3D" Style="{StaticResource Head}"/>
          <ListBox x:Name="Text3d"/>
          <TextBlock x:Name="DepthText" Margin="0,10,0,0"/>
          <Slider x:Name="Depth" Minimum="2" Maximum="14" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="AngleText" Margin="0,10,0,0"/>
          <Slider x:Name="Angle" Minimum="0" Maximum="360" TickFrequency="15" IsSnapToTickEnabled="True"/>
          <CheckBox x:Name="Wobble" Content="3D bergoyang"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Kedalaman" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Trail" Content="Lirik sebelumnya menjorok mundur ke belakang"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem Header="OVERLAY" Style="{StaticResource NavSection}"/>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE7B3;" Style="{StaticResource NavIcon}"/><TextBlock Text="Tampilan" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Tampilan"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Apa saja yang tampil di layar, dan sinkronisasi lirik."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Tampilan cepat" Style="{StaticResource Head}"/>
          <WrapPanel>
          <Button Margin="0,0,8,8" x:Name="PresetFull" Content="Lengkap"/>
          <Button Margin="0,0,8,8" x:Name="PresetLyric" Content="Lirik saja (bersih)"/>
          <Button Margin="0,0,8,8" x:Name="PresetNoArtist" Content="Tanpa nama penyanyi"/>
          </WrapPanel>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Tampilkan" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Lyrics" Content="Lirik"/>
          <CheckBox x:Name="ShowInfo" Content="Nama penyanyi dan judul di atas lirik"/>
          <CheckBox x:Name="ShowNext" Content="Lirik berikutnya (ke depan)"/>
          <CheckBox x:Name="CardArtist" Content="Nama penyanyi di kartu musik"/>
          <CheckBox x:Name="ShowCard" Content="Kartu musik"/>
          <CheckBox x:Name="CardClick" Content="Tombol kartu bisa diklik"/>
          <CheckBox x:Name="Shade" Content="Latar gelap di belakang lirik"/>
          <CheckBox x:Name="Glass" Content="Panel kaca di belakang lirik"/>
          <CheckBox x:Name="FxCode" Content="Efek coding (hujan kode)"/>
          <CheckBox x:Name="FxShapes" Content="Efek bentuk dan ledakan"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Sinkronisasi" Style="{StaticResource Head}"/>
          <TextBlock x:Name="OffsetText" Margin="0,10,0,0"/>
          <Slider x:Name="Offset" Minimum="-10" Maximum="10" TickFrequency="0.25" IsSnapToTickEnabled="True"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Tombol cepat (Ctrl + Alt)" Style="{StaticResource Head}"/>
          <TextBlock Text="O pengaturan   E posisi   N ganti animasi   I gambar lirik   U animasi gambar   C warna otomatis   S ganti gaya   H sembunyi   Q keluar" TextWrapping="Wrap"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8D6;" Style="{StaticResource NavIcon}"/><TextBlock Text="Kartu musik" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Kartu musik"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Kartu pemutar yang melayang di layar game."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Bentuk kartu" Style="{StaticResource Head}"/>
          <ListBox x:Name="CardLayout"/>
          <TextBlock Style="{StaticResource Hint}" Text="Klasik: sampul dan tombol di bawah teks. Kapsul: bulat panjang. Kompak: kecil dengan tombol putar. Poster: tegak dengan sampul besar. Strip tipis: satu baris ramping. Nyalakan Kartu musik di halaman Tampilan untuk melihatnya."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Sampul dan sudut" Style="{StaticResource Head}"/>
          <TextBlock Text="Bentuk sampul (saat piringan hitam mati)" Style="{StaticResource Sub}" Margin="0,0,0,6"/>
          <ListBox x:Name="CardArt"/>
          <TextBlock Text="Sudut kartu" Style="{StaticResource Sub}" Margin="0,8,0,6"/>
          <ListBox x:Name="CardCorner"/>
          <TextBlock Style="{StaticResource Hint}" Text="Bentuk Kapsul selalu bulat penuh."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Variasi latar" Style="{StaticResource Head}"/>
          <ListBox x:Name="CardLook"/>
          <TextBlock Style="{StaticResource Hint}" Text="Gradien memakai warna Kartu atas dan bawah. Solid: satu warna. Aksen: latar mengikuti warna aksen kartu (atau warna lagu kalau warna lirik otomatis menyala), teks menyesuaikan. Garis tepi: latar tipis dengan garis warna aksen."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Piringan dan warna" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Vinyl" Content="Piringan hitam berputar"/>
          <TextBlock x:Name="DiscSpeedText" Margin="0,10,0,0"/>
          <Slider x:Name="DiscSpeed" Minimum="20" Maximum="300" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Animasi di kartu" Margin="0,14,0,4" FontWeight="SemiBold"/>
          <ListBox x:Name="CardAnim">
            <ListBox.ItemsPanel><ItemsPanelTemplate><UniformGrid Columns="2"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
          <TextBlock x:Name="CardAnimSpeedText" Margin="0,10,0,0"/>
          <Slider x:Name="CardAnimSpeed" Minimum="50" Maximum="200" TickFrequency="10" IsSnapToTickEnabled="True"/>
          <TextBlock x:Name="CardAlphaText" Margin="0,10,0,0"/>
          <Slider x:Name="CardAlpha" Minimum="30" Maximum="100" TickFrequency="5" IsSnapToTickEnabled="True"/>
          <WrapPanel>
          <Button Margin="0,0,8,8" x:Name="CardColors" Content="Atur warna kartu"/>
          <Button Margin="0,0,8,8" x:Name="CardAuto" Content="Aksen ikut warna lirik"/>
          </WrapPanel>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE9D9;" Style="{StaticResource NavIcon}"/><TextBlock Text="Performa (FPS)" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Performa (FPS)"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Seimbangkan kehalusan dan beban CPU supaya game tetap lancar."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Paket cepat" Style="{StaticResource Head}"/>
          <WrapPanel>
          <Button Margin="0,0,8,8" x:Name="PresetEco" Content="Hemat (paling ringan untuk game)"/>
          <Button Margin="0,0,8,8" x:Name="PresetBalanced" Content="Seimbang (bawaan)"/>
          <Button Margin="0,0,8,8" x:Name="PresetSmooth" Content="Halus (semua 60 fps)"/>
          </WrapPanel>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Kecepatan frame (FPS)" Style="{StaticResource Head}"/>
          <TextBlock x:Name="AnimFpsText" Margin="0,10,0,0"/>
          <Slider x:Name="AnimFps" Minimum="15" Maximum="144" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Animasi lirik masuk, huruf meloncat, dan perpindahan lokasi." TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          <TextBlock x:Name="MotionFpsText" Margin="0,10,0,0"/>
          <Slider x:Name="MotionFps" Minimum="10" Maximum="60" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Gerakan tanpa henti, gradien bergerak, dan warna pelangi." TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          <TextBlock x:Name="FxFpsText" Margin="0,10,0,0"/>
          <Slider x:Name="FxFps" Minimum="5" Maximum="60" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Hujan kode dan bentuk melayang di latar." TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          <TextBlock x:Name="DrawFpsText" Margin="0,10,0,0"/>
          <Slider x:Name="DrawFps" Minimum="10" Maximum="60" TickFrequency="1" IsSnapToTickEnabled="True"/>
          <TextBlock Text="Seberapa sering lirik dan highlight huruf dicek. Naikkan agar highlight lebih tepat waktu; turunkan agar lebih hemat CPU." TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel><TextBlock Text="Hemat daya" Style="{StaticResource Head}"/>
          <CheckBox x:Name="Eco" Content="Prioritas rendah dan core efisiensi (aktif setelah dibuka ulang)"/>
          <TextBlock Text="Animasi tanpa henti beristirahat sendiri bila tidak ada musik lebih dari 20 detik. FPS yang lebih rendah = CPU dan GPU lebih ringan; angka tinggi hanya terasa kalau layar kamu 90 Hz ke atas." Margin="0,10,0,0" TextWrapping="Wrap" Style="{StaticResource Hint}"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem Header="APLIKASI" Style="{StaticResource NavSection}"/>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE771;" Style="{StaticResource NavIcon}"/><TextBlock Text="Tema" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Tema"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Atur warna dan bentuk jendela aplikasi ini."/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Tema warna" Style="{StaticResource Head}"/>
          <ListBox x:Name="Theme"/>
          <TextBlock Style="{StaticResource Hint}" Text="Pilih satu, semua jendela aplikasi (pengaturan, PNGTuber, panel pemutar, menu tray) ikut berubah. Ikuti Windows memilih gelap atau terang sesuai pengaturan Windows."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Warna aksen" Style="{StaticResource Head}"/>
          <WrapPanel x:Name="AccentSwatches"/>
          <Button x:Name="AppAccent" Content="Pilih warna aksen sendiri" HorizontalAlignment="Left" Margin="0,6,0,0"/>
          <TextBlock Style="{StaticResource Hint}" Text="Aksen dipakai untuk tombol utama, tab aktif, slider, dan saklar. Bisa diganti tanpa mengubah tema."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Warna latar sendiri" Style="{StaticResource Head}"/>
          <WrapPanel>
            <Button x:Name="AppColors" Content="Atur warna latar" Margin="0,0,8,0"/>
            <Button x:Name="AppSurface" Content="Atur warna panel kartu"/>
          </WrapPanel>
          <TextBlock Style="{StaticResource Hint}" Text="Mengubah warna latar atau panel membuat tema menjadi Kustom. Warna teks menyesuaikan sendiri (gelap atau terang) supaya tetap terbaca."/>
          </StackPanel></Border>
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <TextBlock Text="Bentuk sudut" Style="{StaticResource Head}"/>
          <ListBox x:Name="UiRadius"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
      <TabItem>
        <TabItem.Header><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE765;" Style="{StaticResource NavIcon}"/><TextBlock Text="Shortcut" FontSize="13.5" VerticalAlignment="Center"/></StackPanel></TabItem.Header>
        <DockPanel Margin="30,18,10,0">
          <StackPanel DockPanel.Dock="Top" Margin="0,0,20,16">
            <TextBlock Style="{StaticResource PageTitle}" Text="Shortcut"/>
            <TextBlock Style="{StaticResource PageSub}" Text="Klik kotak tombol, lalu tekan kombinasi yang kamu mau. Berlaku juga saat di dalam game."/>
            <TextBlock x:Name="HotkeyStatus" TextWrapping="Wrap" Foreground="{DynamicResource Accent}" Margin="0,6,0,0"/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Margin="0,0,20,22">
          <Border Style="{StaticResource CardBox}"><StackPanel>
          <StackPanel x:Name="HotkeyList"/>
          <Button x:Name="HotkeyReset" HorizontalAlignment="Left" Content="Kembalikan semua ke bawaan" Margin="0,12,0,0"/>
          </StackPanel></Border>
          </StackPanel></ScrollViewer>
        </DockPanel>
      </TabItem>
    </TabControl>
        <Border x:Name="PvPanel" Margin="220,0,0,0" Padding="30,16,30,0" VerticalAlignment="Top">
          <StackPanel>
            <Border x:Name="PreviewPane" Height="172" CornerRadius="{DynamicResource RadMd}" BorderBrush="{DynamicResource Line}" BorderThickness="1" ClipToBounds="True">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#FF252C42" Offset="0"/>
                  <GradientStop Color="#FF0B0D13" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
              <Grid>
                <Rectangle x:Name="PreviewMirror" Margin="6"/>
                <TextBlock x:Name="PreviewNote" Foreground="#CCFFFFFF" TextWrapping="Wrap" TextAlignment="Center" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="16"/>
              </Grid>
            </Border>
            <WrapPanel>
              <CheckBox x:Name="PvShow" Content="Pratinjau" Margin="0,10,20,0"/>
              <CheckBox x:Name="PvLoop" Content="Putar berulang (saat musik berhenti)" Margin="0,10,20,0"/>
              <CheckBox x:Name="PvHover" Content="Coba saat kursor di atas animasi / font" Margin="0,10,0,0"/>
            </WrapPanel>
          </StackPanel>
        </Border>
      </Grid>
      </Border>
    </DockPanel>
    </Border>
  </Grid>
</Window>
"@
# slider / checkbox name -> setting name
$sliders = @{ CardAnimSpeed = 'cardAnimSpeed'; Strength = 'strength'; Speed = 'speed'; Size = 'size'; TextX = 'textX'; TextY = 'textY'; LineGap = 'line'; WidthBar = 'width'; HeightBar = 'height'; RotX = 'rotX'; RotY = 'rotY'; RotZ = 'rotZ'; Fov = 'fov'; MotionPower = 'motionPower'; MotionSpeed = 'motionSpeed'; GradAngle = 'gradAngle'; OutlineSize = 'outlineSize'; MoveEvery = 'moveEvery'; MoveTime = 'moveTime'; DiscSpeed = 'discSpeed'; CardAlpha = 'cardAlpha'; Depth = 'depth'; Angle = 'angle3d'; Offset = 'offset'; AutoPerspPower = 'autoPerspPower'
    FxFps = 'fxFps'; MotionFps = 'motionFps'; AnimFps = 'animFps'; DrawFps = 'drawFps'; JumpHeight = 'jumpHeight'; JumpTime = 'jumpTime'; JumpScale = 'jumpScale'; GlowSize = 'glowSize'; GlowPower = 'glowPower'; HiGlowSize = 'hiGlowSize'
    PicSize = 'picSize'; PicDelay = 'picDelay'; PicAlpha = 'picAlpha'
    ColGap = 'colGap'; ColSize = 'colSize'; ColVar = 'colVar'; IgHeight = 'igHeight'; IgSize = 'igSize'; LiqPower = 'liqPower' }
$checks = @{ Arrows = 'arrows'; AutoPersp = 'autoPersp'; Stack = 'stack'; GenreAuto = 'genreAuto'; GenreFont = 'genreFont'; Lyrics = 'lyrics'; ShowCard = 'card'; CardClick = 'cardClick'; Shade = 'shade'; FxCode = 'fxCode'; FxShapes = 'fxShapes'; Rainbow = 'rainbow'; Gradient = 'gradient'; GradMove = 'gradMove'; Vinyl = 'vinyl'; Outline = 'outline'; Trail = 'trail'; Wobble = 'wobble'; ShowInfo = 'showInfo'; ShowNext = 'showNext'; CardArtist = 'cardArtist'; Bold = 'bold'; Italic = 'italic'; Glass = 'glass'; Eco = 'eco'; HiGlow = 'hiGlow'; PicOn = 'pic'; PicBorder = 'picBorder'; PicShadow = 'picShadow'; AutoColor = 'autoColor'; ColSafe = 'colSafe'; LiqBlobs = 'liqBlobs'; PvShow = 'pvShow'; PvLoop = 'pvLoop'; PvHover = 'pvHover' }
$labels = @{ Strength = 'Kekuatan animasi: {0}%'; Speed = 'Kecepatan animasi: {0}%'; Size = 'Ukuran huruf: {0}'; TextX = 'Lebar huruf: {0}%'; TextY = 'Tinggi huruf: {0}%'
    LineGap = 'Jarak baris: {0}%'; WidthBar = 'Lebar area: {0}% layar'; HeightBar = 'Tinggi area: {0}% layar'; RotX = 'X Rotate: {0}'; RotY = 'Y Rotate: {0}'; RotZ = 'Z Rotate: {0}'; Fov = 'FoV: {0}'; MotionPower = 'Kekuatan gerak: {0}%'; MotionSpeed = 'Kecepatan gerak: {0}%'; GradAngle = 'Arah gradien: {0} derajat'; OutlineSize = 'Tebal outline: {0}'; MoveEvery = 'Pindah setiap {0} baris lirik'; MoveTime = 'Lama meluncur: {0} ms (0 = langsung)'; DiscSpeed = 'Kecepatan piringan: {0}%'; CardAnimSpeed = 'Kecepatan animasi kartu: {0}%'; CardAlpha = 'Kepekatan kartu: {0}%'; Depth = 'Ketebalan 3D: {0} lapis'; Angle = 'Arah 3D: {0} derajat'; Offset = 'Sinkronisasi: {0} detik (+ lebih cepat)'; AutoPerspPower = 'Kekuatan perspektif otomatis: {0}%'
    FxFps = 'FPS efek latar: {0}'; MotionFps = 'FPS gerakan tanpa henti: {0}'; AnimFps = 'FPS animasi lirik dan lompat: {0}'; DrawFps = 'Pengecekan lirik dan highlight: {0} kali per detik'
    JumpHeight = 'Tinggi lompatan: {0}% dari ukuran huruf'; JumpTime = 'Lama satu lompatan: {0} ms'; JumpScale = 'Pembesaran saat melompat: {0}%'; GlowSize = 'Besar bayangan / cahaya teks: {0}'; GlowPower = 'Kekuatan bayangan: {0}%'; HiGlowSize = 'Besar cahaya huruf: {0}'
    PicSize = 'Ukuran gambar: {0} px'; PicDelay = 'Jeda gambar setelah lirik muncul: {0} ms'; PicAlpha = 'Kepekatan gambar: {0}%'
    ColGap = 'Jarak antar kata: {0}%'; ColSize = 'Ukuran kata dasar: {0}%'; ColVar = 'Variasi ukuran antar kata: {0}%'; IgHeight = 'Tinggi daftar komentar / editor VS Code: {0} px'; IgSize = 'Besar tampilan Instagram / VS Code: {0}%'; LiqPower = 'Kekuatan efek liquid pada jendela: {0}%' }
$modes = 'Otomatis bergantian', 'Acak', 'Pilih sendiri'
$targets = [ordered]@{ 'Lirik' = 'color'; 'Lirik belum' = 'color2'; 'Gradien 2' = 'grad2'; 'Gradien 3' = 'grad3'; 'Efek' = 'colorFx'
    'Kartu atas' = 'cardTop'; 'Kartu bawah' = 'cardBottom'; 'Teks kartu' = 'cardText'; 'Aksen kartu' = 'cardAccent'
    'App latar' = 'uiTop'; 'App panel' = 'uiBottom'; 'Aksen app' = 'uiAccent'; 'Outline' = 'outlineColor'; 'Highlight' = 'hiColor'
    'Teks dalam kotak' = 'hiInkColor'; 'Cahaya huruf' = 'jumpGlowColor'; 'Bayangan teks' = 'shadowColor'; 'Lirik berikutnya' = 'nextColor'
    'Info judul' = 'infoColor'; 'Latar gelap' = 'shadeColor'; 'Warna 3D' = 'depthColor' }
# what "Reset warna ini" goes back to (null = automatic)
$colorDefaults = @{ color = $null; color2 = '#FFFFFFFF'; grad2 = '#FFFF5FA2'; grad3 = '#FF7C5CFF'; colorFx = $null
    cardTop = '#FF575B72'; cardBottom = '#FF1C1C28'; cardText = '#FFFFFFFF'; cardAccent = $null
    uiTop = '#FF111317'; uiBottom = '#FF1A1D23'; uiAccent = '#FF4C8DFF'; outlineColor = '#FF000000'; hiColor = '#FFFFFFFF'
    hiInkColor = $null; jumpGlowColor = $null; shadowColor = '#FF000000'; nextColor = '#80FFFFFF'; infoColor = '#B0FFFFFF'; shadeColor = '#99000000'; depthColor = $null }

# a slider drag fires many events: redraw about 12 times a second instead of on every event
$script:applyTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:applyTimer.Interval = [TimeSpan]::FromMilliseconds(80)
$script:applyTimer.Add_Tick({
    $script:applyTimer.Stop()
    try { Apply-Style; Apply-Position; Apply-Mode } catch { Write-Log "apply: $_" }
    if ($script:picPreview) { $script:picPreview = $false; try { Show-Preview } catch { Write-Log "preview: $_" } }
    if ($script:colPreview) { $script:colPreview = $false; try { Show-CollagePreview } catch { Write-Log "preview kolase: $_" } }
})
function Update-Labels {
    foreach ($n in $sliders.Keys) { $script:ui["${n}Text"].Text = $labels[$n] -f $cfg[$sliders[$n]] }
}
function Read-Settings([string]$name) {
    if ($script:loading -or $null -eq $script:settingsWin) { return }
    if ($script:editing) { Save-Layout }
    if ($sliders.ContainsKey($name)) { $cfg[$sliders[$name]] = [Math]::Round($script:ui[$name].Value, 2) }
    if ($checks.ContainsKey($name)) { $cfg[$checks[$name]] = [bool]$script:ui[$name].IsChecked }
    if ($sliders.ContainsKey($name)) { $script:ui["${name}Text"].Text = $labels[$name] -f $cfg[$sliders[$name]] }
    if ($checks.ContainsKey($name) -and $name -like 'Pic*') { $script:picPreview = $true }
    if ($checks.ContainsKey($name) -and $name -like 'Col*') { $script:colPreview = $true }
    if ($sliders.ContainsKey($name) -and $name -like 'Ig*') { $script:colPreview = $true }
    if (($sliders.ContainsKey($name) -or $checks.ContainsKey($name)) -and $name -like 'Liq*') { $script:colPreview = $true }
    if (-not $script:applyTimer.IsEnabled) { $script:applyTimer.Start() }
    Save-Config
}
function Fill-Anims {
    $script:loading = $true
    $script:ui.Anim.Items.Clear()
    $category = [string]$script:ui.Category.SelectedItem
    $query = ([string]$script:ui.Search.Text).Trim()
    $names = if ($query) { $animNames | Where-Object { $_.IndexOf($query, [StringComparison]::OrdinalIgnoreCase) -ge 0 } }
             elseif ($category) { $library[$category] | ForEach-Object { $_.name } }
    foreach ($name in $names) { [void]$script:ui.Anim.Items.Add($name) }
    $script:ui.Anim.SelectedItem = [string]$cfg.anim
    $script:loading = $false
}
function Sync-Mode {
    $script:ui.Mode.SelectedIndex = if ($cfg.anim -eq 'auto') { 0 } elseif ($cfg.anim -eq 'random') { 1 } else { 2 }
}

# ----- colour wheel -----
function Get-TargetKey { $targets[[string]$script:ui.Target.SelectedItem] }
function Get-TargetColor {
    $key = Get-TargetKey
    $hex = $cfg[$key]
    if (-not $hex) {
        if ($key -eq 'jumpGlowColor') { $hex = $cfg.hiColor }
        elseif ($key -eq 'hiInkColor') { $hex = '#FF000000' }
        elseif ($key -in 'colorFx', 'cardAccent', 'depthColor' -and $cfg.color) { $hex = $cfg.color }
        else { $hex = Get-StyleColor }
    }
    ConvertTo-Color $hex
}
function ConvertFrom-Hsv([double]$h, [double]$s, [double]$v) {
    $rgb = [Native]::HsvToRgb($h, $s, $v)
    [System.Windows.Media.Color]::FromRgb($rgb[0], $rgb[1], $rgb[2])
}
function Show-Color($color, $alphaPercent = $null) {
    $script:loading = $true
    $hsv = [Native]::RgbToHsv($color.R, $color.G, $color.B)
    # grey or black has no real hue / saturation: keep the last ones so the sliders do not jump back
    if ($null -eq $script:hue -or ($hsv[1] -gt 0.001 -and $hsv[2] -gt 0.001)) { $script:hue = $hsv[0] }
    if ($null -eq $script:sat -or $hsv[2] -gt 0.001) { $script:sat = $hsv[1] }
    $script:ui.Bright.Value = $hsv[2] * 100
    $script:ui.Hue.Value = $script:hue
    $script:ui.Sat.Value = $script:sat * 100
    $script:ui.Alpha.Value = if ($null -ne $alphaPercent) { [double]$alphaPercent } else { $color.A / 2.55 }
    $angle = $script:hue * [Math]::PI / 180
    [System.Windows.Controls.Canvas]::SetLeft($script:ui.Marker, 110 + [Math]::Cos($angle) * $script:sat * 109 - 9)
    [System.Windows.Controls.Canvas]::SetTop($script:ui.Marker, 110 + [Math]::Sin($angle) * $script:sat * 109 - 9)
    $solid = New-Object System.Windows.Media.SolidColorBrush($color)
    $script:ui.Marker.Fill = $solid
    $script:ui.Swatch.Background = $solid
    $script:ui.Hex.Text = '#{0:X2}{1:X2}{2:X2}' -f $color.R, $color.G, $color.B
    $script:loading = $false
}
function Set-TargetColor($color) {
    $key = Get-TargetKey
    $percent = [Math]::Max([double]0, [Math]::Min([double]100, [double]$script:ui.Alpha.Value))
    $alpha = [byte][Math]::Round($percent * 2.55)
    $cfg[$key] = '#{0:X2}{1:X2}{2:X2}{3:X2}' -f $alpha, $color.R, $color.G, $color.B
    if ($key -eq 'hiColor' -and [int]$cfg.hiMode -eq 0) {
        $cfg.hiMode = 1
        $script:loading = $true; $script:ui.HiMode.SelectedIndex = 1; $script:loading = $false
    }
    if ($key -eq 'outlineColor') {
        $cfg.outline = $true
        $script:loading = $true; $script:ui.Outline.IsChecked = $true; $script:loading = $false
    }
    if ($key -eq 'color' -and $cfg.autoColor) {
        $cfg.autoColor = $false
        $script:loading = $true; $script:ui.AutoColor.IsChecked = $false; $script:loading = $false
    }
    if ($key -in 'uiTop', 'uiBottom') {
        $cfg.uiTheme = 'Kustom'
        $script:loading = $true; $script:ui.Theme.SelectedItem = $null; $script:loading = $false
    }
    if ($key -eq 'uiAccent') { Update-AccentDots $script:ui.AccentSwatches }
    if ($key -in 'color', 'color2', 'grad2', 'grad3', 'colorFx') {
        $cfg.rainbow = $false
        if ($key -in 'grad2', 'grad3') { $cfg.gradient = $true }
        $script:loading = $true; $script:ui.Rainbow.IsChecked = $false; $script:ui.Gradient.IsChecked = [bool]$cfg.gradient; $script:loading = $false
    }
    Apply-Colors
    Show-Color $color $percent
}
# hue / saturation / brightness sliders: rebuild the colour of the selected target
function Apply-Hsv {
    Set-TargetColor (ConvertFrom-Hsv $script:hue $script:sat ($script:ui.Bright.Value / 100))
    Save-Config
}
function Select-WheelPoint($point) {
    $dx = $point.X - 110; $dy = $point.Y - 110
    $hue = ([Math]::Atan2($dy, $dx) * 180 / [Math]::PI + 360) % 360
    $sat = [Math]::Min([double]1, [double]([Math]::Sqrt($dx * $dx + $dy * $dy) / 109))
    $value = $script:ui.Bright.Value / 100
    if ($value -lt 0.05) { $value = 1 }
    Set-TargetColor (ConvertFrom-Hsv $hue $sat $value)
}

function Sync-Settings {
    if ($null -eq $script:settingsWin) { return }
    $script:loading = $true
    foreach ($n in $sliders.Keys) { $script:ui[$n].Value = [double]$cfg[$sliders[$n]] }
    foreach ($n in $checks.Keys) { $script:ui[$n].IsChecked = [bool]$cfg[$checks[$n]] }
    $script:ui.Style.SelectedIndex = [int]$cfg.style % $styles.Count
    $script:ui.Motion.SelectedIndex = [int]$cfg.motion
    $script:ui.MoveMode.SelectedIndex = [int]$cfg.moveMode
    $script:ui.Spots.SelectedItems.Clear()
    foreach ($i in @($cfg.spots)) { [void]$script:ui.Spots.SelectedItems.Add($script:ui.Spots.Items[[int]$i]) }
    $script:ui.Text3d.SelectedIndex = [int]$cfg.text3d
    $script:ui.HiMode.SelectedIndex = [int]$cfg.hiMode
    $script:ui.JumpStyle.SelectedIndex = [int]$cfg.hiJump
    foreach ($n in $picLists.Keys) { $script:ui[$n].SelectedIndex = [int]$cfg[$picLists[$n]] }
    foreach ($n in $colLists.Keys) { $script:ui[$n].SelectedIndex = [int]$cfg[$colLists[$n]] }
    $script:ui.WeightList.SelectedIndex = [int]$cfg.weight
    Sync-ThemeList $script:ui.Theme
    foreach ($n in $cardLists.Keys) { $script:ui[$n].SelectedIndex = [int]$cfg[$cardLists[$n]] }
    $script:ui.UiRadius.SelectedIndex = [Math]::Max(0, [Math]::Min(2, [int]$cfg.uiRadius))
    Update-AccentDots $script:ui.AccentSwatches
    $script:ui.TextCase.SelectedIndex = [int]$cfg.textCase
    $script:ui.Font.SelectedItem = $null
    foreach ($item in $script:ui.Font.Items) { if ($item.Tag -eq $cfg.font) { $script:ui.Font.SelectedItem = $item } }
    Sync-Mode
    $script:ui.Anim.SelectedItem = [string]$cfg.anim
    Update-Labels
    $script:loading = $false
    Show-Color (Get-TargetColor)
}
function Set-View([bool]$showInfo, [bool]$showNext, [bool]$extras) {
    $cfg.showInfo = $showInfo; $cfg.showNext = $showNext
    $cfg.card = $extras; $cfg.cardArtist = $extras; $cfg.shade = $extras
    if (-not $extras) { $cfg.glass = $false; $cfg.fxCode = $false; $cfg.fxShapes = $false }
    Apply-Style; Save-Config; Sync-Settings; Show-Preview
}
# the parameter names must not clash with script variables ($fx is the effects canvas): called functions would see them
function Set-Fps([int]$fpsFx, [int]$fpsMotion, [int]$fpsAnim, [int]$fpsDraw) {
    $cfg.fxFps = $fpsFx; $cfg.motionFps = $fpsMotion; $cfg.animFps = $fpsAnim; $cfg.drawFps = $fpsDraw
    Apply-Style; Save-Config; Sync-Settings; Show-Preview
}
function Set-Tilt($x, $y, $z, $fov) {
    $cfg.rotX = $x; $cfg.rotY = $y; $cfg.rotZ = $z; $cfg.fov = $fov
    Apply-Style; Save-Config; Sync-Settings; Show-Preview
}
# jump to the colour tab with a target selected
function Open-Wheel([string]$target) {
    $tab = $script:ui.Wheel
    while ($tab -and $tab -isnot [System.Windows.Controls.TabItem]) { $tab = [System.Windows.LogicalTreeHelper]::GetParent($tab) }
    if ($tab) { $tab.IsSelected = $true }
    $script:ui.Target.SelectedItem = $target
}
function Reset-Position {
    $cfg.lyricX = $null; $cfg.lyricY = $null; $cfg.cardX = $null; $cfg.cardY = $null
    $cfg.igX = 0; $cfg.igY = 0
    $cfg.width = 60; $cfg.height = 40
    Apply-Position; Save-Config; Sync-Settings
}
function Show-Settings {
    if ($script:settingsWin) { [void]$script:settingsWin.Activate(); return }
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $setXaml))
    $script:ui = @{}
    $names = @($sliders.Keys) + @($sliders.Keys | ForEach-Object { "${_}Text" }) + @($checks.Keys) +
        'Preview', 'Edit', 'Reset', 'Mode', 'Category', 'Anim', 'Motion', 'Style', 'Target', 'Wheel', 'WheelImage', 'Marker', 'Bright', 'Swatch', 'Hex', 'Font', 'Swatches', 'TitleBar', 'Minimize', 'CloseWin', 'Text3d', 'Search', 'PresetFull', 'PresetLyric', 'PresetNoArtist', 'Tilt0', 'Tilt1', 'Tilt2', 'Tilt3', 'CardColors', 'CardAuto', 'AppColors', 'AppSurface', 'AppAccent', 'AccentSwatches', 'UiRadius', 'Nav', 'Theme', 'CardLayout', 'CardArt', 'CardCorner', 'CardLook', 'CardAnim', 'OutlineColor', 'MoveMode', 'Spots', 'HiMode', 'HiColor',
        'JumpStyle', 'JumpGlowColor', 'WeightList', 'TextCase', 'FontSearch', 'AddFont', 'FontStatus', 'ShadowColor', 'Hue', 'Sat', 'Alpha', 'ColorReset', 'PresetEco', 'PresetBalanced', 'PresetSmooth', 'PicSource', 'PicLayout', 'PicShape', 'PicAnim', 'PicMotion', 'ColDir', 'ColAlign', 'ColTry', 'SceneVs', 'SceneIg', 'SceneFull', 'SceneReset', 'PngTuber', 'HotkeyList', 'HotkeyReset', 'HotkeyStatus', 'HotkeyHint', 'PreviewPane', 'PreviewMirror', 'PreviewNote', 'PvPanel'
    foreach ($n in $names) { $script:ui[$n] = $w.FindName($n) }
    # the preview floats above the page column: push the pages down by its height
    $script:ui.PvPanel.add_SizeChanged({ param($sender, $e) $script:ui.Nav.Padding = New-Object System.Windows.Thickness(0, $sender.ActualHeight, 0, 0) })
    foreach ($s in $styles) { [void]$script:ui.Style.Items.Add($s.name) }
    foreach ($m in $modes) { [void]$script:ui.Mode.Items.Add($m) }
    foreach ($m in $motions) { [void]$script:ui.Motion.Items.Add($m.name) }
    foreach ($t in @($script:uiAutoName) + @($script:uiPresets.Keys)) { [void]$script:ui.Theme.Items.Add((New-ThemeTile $w $t)) }
    foreach ($t in $script:uiRadiusNames) { [void]$script:ui.UiRadius.Items.Add($t) }
    Add-AccentDots $script:ui.AccentSwatches
    foreach ($n in $cardChoices.Keys) { foreach ($v in $cardChoices[$n]) { [void]$script:ui[$n].Items.Add($v) } }
    foreach ($m in $moveModes) { [void]$script:ui.MoveMode.Items.Add($m) }
    foreach ($n in $spotNames) { [void]$script:ui.Spots.Items.Add($n) }
    foreach ($c in $library.Keys) { [void]$script:ui.Category.Items.Add($c) }
    foreach ($t in $targets.Keys) { [void]$script:ui.Target.Items.Add($t) }
    $script:ui.Target.SelectedIndex = 0
    foreach ($t in $types3d) { [void]$script:ui.Text3d.Items.Add($t) }
    foreach ($m in $hiModes) { [void]$script:ui.HiMode.Items.Add($m.name) }
    foreach ($jumpName in $jumpStyles) { [void]$script:ui.JumpStyle.Items.Add($jumpName) }
    foreach ($v in $colDirs) { [void]$script:ui.ColDir.Items.Add($v) }
    foreach ($v in $colAligns) { [void]$script:ui.ColAlign.Items.Add($v) }
    foreach ($v in $picSources) { [void]$script:ui.PicSource.Items.Add($v) }
    foreach ($v in $picLayouts) { [void]$script:ui.PicLayout.Items.Add($v) }
    foreach ($v in $picShapes) { [void]$script:ui.PicShape.Items.Add($v) }
    foreach ($v in $picMotions) { [void]$script:ui.PicMotion.Items.Add($v) }
    foreach ($v in $picStyles) { [void]$script:ui.PicAnim.Items.Add($v.name) }
    foreach ($weightName in $weightNames) { [void]$script:ui.WeightList.Items.Add($weightName) }
    foreach ($caseName in $caseNames) { [void]$script:ui.TextCase.Items.Add($caseName) }
    foreach ($name in $fontMap.Keys) {
        $item = New-Object System.Windows.Controls.ListBoxItem
        $item.Content = $name
        $item.Tag = $name
        $item.FontFamily = $fontMap[$name]
        [void]$script:ui.Font.Items.Add($item)
    }
    foreach ($hex in '#FFFFFF', '#FF3B30', '#FF9500', '#FFCC00', '#34C759', '#00E5C7', '#32ADE6', '#007AFF', '#5856D6', '#AF52DE', '#FF2D55', '#FFD27A') {
        $dot = New-Object System.Windows.Shapes.Ellipse
        $dot.Width = 28; $dot.Height = 28; $dot.Margin = '0,0,8,8'; $dot.Cursor = 'Hand'
        $dot.Fill = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $hex)
        $dot.add_MouseLeftButtonDown({ param($sender, $e) Set-TargetColor $sender.Fill.Color; Save-Config; Show-Preview })
        [void]$script:ui.Swatches.Children.Add($dot)
    }
    $pixels = [Native]::Wheel(440)
    $wheelBitmap = [System.Windows.Media.Imaging.BitmapSource]::Create(440, 440, 96, 96,
        [System.Windows.Media.PixelFormats]::Bgra32, $null, $pixels, 440 * 4)
    $wheelBitmap.Freeze()
    $script:ui.WheelImage.Source = $wheelBitmap
    $pixels = $null
    $w.Height = [Math]::Min(920, $screenH - 40)
    if (Test-Path -LiteralPath $iconFile) { $w.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([uri]$iconFile) }
    $script:settingsWin = $w
    Register-Themed $w

    $selected = 'Gerak'
    foreach ($c in $library.Keys) { if (@($library[$c] | ForEach-Object { $_.name }) -contains $cfg.anim) { $selected = $c } }
    $script:ui.Category.SelectedItem = $selected
    Fill-Anims
    Sync-Settings
    Apply-Theme

    foreach ($n in $sliders.Keys) { $script:ui[$n].add_ValueChanged({ param($sender, $e) Read-Settings $sender.Name }) }
    foreach ($n in $checks.Keys) { $script:ui[$n].add_Click({ param($sender, $e) Read-Settings $sender.Name; Show-Color (Get-TargetColor) }) }
    $script:ui.Category.add_SelectionChanged({ Fill-Anims })
    $script:ui.Anim.add_SelectionChanged({
        if ($script:loading -or $null -eq $script:ui.Anim.SelectedItem) { return }
        $cfg.anim = [string]$script:ui.Anim.SelectedItem
        Sync-Mode; Save-Config; Show-Preview
    })
    $script:ui.Mode.add_SelectionChanged({
        if ($script:loading) { return }
        $i = $script:ui.Mode.SelectedIndex
        if ($i -eq 0) { $cfg.anim = 'auto' } elseif ($i -eq 1) { $cfg.anim = 'random' }
        elseif ($animNames -notcontains $cfg.anim) { $cfg.anim = $animNames[0] }
        $script:loading = $true; $script:ui.Anim.SelectedItem = [string]$cfg.anim; $script:loading = $false
        Save-Config; Show-Preview
    })
    $script:ui.Motion.add_SelectionChanged({
        if ($script:loading) { return }
        $cfg.motion = $script:ui.Motion.SelectedIndex; Apply-View; Apply-Motion; Save-Config; Show-Preview
    })
    $script:ui.Style.add_SelectionChanged({
        if ($script:loading) { return }
        # a ready-made style replaces the custom colours
        $cfg.style = $script:ui.Style.SelectedIndex; $cfg.font = ''; $cfg.color = $null; $cfg.colorFx = $null; $cfg.color2 = '#FFFFFFFF'
        Apply-Style; Save-Config; Show-Color (Get-TargetColor)
    })
    $script:ui.Font.add_SelectionChanged({
        if ($script:loading -or $null -eq $script:ui.Font.SelectedItem) { return }
        $cfg.font = [string]$script:ui.Font.SelectedItem.Tag
        Apply-Style; Save-Config; Show-Preview
    })
    $script:ui.Text3d.add_SelectionChanged({
        if ($script:loading) { return }
        $cfg.text3d = $script:ui.Text3d.SelectedIndex; Update-3D; Save-Config; Show-Preview
    })
    $script:ui.Search.add_TextChanged({ Fill-Anims })
    $script:ui.PresetFull.add_Click({ Set-View $true $true $true })
    $script:ui.PresetLyric.add_Click({ Set-View $false $false $false })
    $script:ui.PresetNoArtist.add_Click({ Set-View $false $true $true; $cfg.cardArtist = $false; Apply-Style; Save-Config; Sync-Settings })
    $script:ui.Tilt0.add_Click({ Set-Tilt 0 0 0 70 })
    $script:ui.Tilt1.add_Click({ Set-Tilt 5 -32 0 70 })
    $script:ui.Tilt3.add_Click({ Set-Tilt -40 0 0 80 })
    $script:ui.Tilt2.add_Click({
        $names = @($styles | ForEach-Object { $_.name })
        $cfg.style = [Array]::IndexOf($names, 'Piksel'); $cfg.font = ''
        $cfg.color = '#FF000000'; $cfg.color2 = '#FF000000'
        $cfg.shade = $false; $cfg.glass = $false; $cfg.rainbow = $false; $cfg.gradient = $false; $cfg.text3d = 0; $cfg.line = 130
        Set-Tilt 5 -32 0 70
    })
    $script:ui.CardColors.add_Click({ Open-Wheel 'Kartu atas' })
    $script:ui.AppColors.add_Click({ Open-Wheel 'App latar' })
    $script:ui.AppSurface.add_Click({ Open-Wheel 'App panel' })
    $script:ui.AppAccent.add_Click({ Open-Wheel 'Aksen app' })
    foreach ($n in $cardLists.Keys) {
        $script:ui[$n].add_SelectionChanged({
            param($sender, $e)
            if ($script:loading -or $sender.SelectedIndex -lt 0) { return }
            $cfg[$cardLists[$sender.Name]] = $sender.SelectedIndex
            try { Apply-CardLayout; Apply-Theme } catch { Write-Log "kartu: $_ $($_.ScriptStackTrace)" }
            Save-Config
        })
    }
    $script:ui.UiRadius.add_SelectionChanged({
        if ($script:loading -or $script:ui.UiRadius.SelectedIndex -lt 0) { return }
        $cfg.uiRadius = $script:ui.UiRadius.SelectedIndex
        Apply-Theme; Save-Config
    })
    $script:ui.CardAuto.add_Click({ $cfg.cardAccent = $null; Apply-Theme; Save-Config })
    $script:ui.Theme.add_SelectionChanged({
        if ($script:loading -or $null -eq $script:ui.Theme.SelectedItem) { return }
        Set-UiTheme ([string]$script:ui.Theme.SelectedItem.Tag)
        Update-AccentDots $script:ui.AccentSwatches
    })
    $script:ui.OutlineColor.add_Click({ Open-Wheel 'Outline' })
    $script:ui.HiColor.add_Click({ Open-Wheel 'Highlight' })
    $script:ui.HiMode.add_SelectionChanged({
        if ($script:loading -or $script:ui.HiMode.SelectedIndex -lt 0) { return }
        $cfg.hiMode = $script:ui.HiMode.SelectedIndex
        try { Apply-Highlight } catch { Write-Log "highlight: $_ $($_.ScriptStackTrace)" }
        Save-Config; Show-Preview
    })
    $script:ui.JumpStyle.add_SelectionChanged({
        if ($script:loading -or $script:ui.JumpStyle.SelectedIndex -lt 0) { return }
        $cfg.hiJump = $script:ui.JumpStyle.SelectedIndex
        if ([int]$cfg.hiJump -gt 0 -and [int]$cfg.hiMode -eq 0) {
            $cfg.hiMode = 1
            $script:loading = $true; $script:ui.HiMode.SelectedIndex = 1; $script:loading = $false
        }
        try { Apply-Highlight } catch { Write-Log "jump: $_ $($_.ScriptStackTrace)" }
        Save-Config; Show-Preview
    })
    foreach ($n in $colLists.Keys) {
        $script:ui[$n].add_SelectionChanged({
            param($sender, $e)
            if ($script:loading -or $sender.SelectedIndex -lt 0) { return }
            $cfg[$colLists[$sender.Name]] = $sender.SelectedIndex
            Save-Config; Show-CollagePreview
        })
    }
    $script:ui.ColTry.add_Click({ Show-CollagePreview })
    $script:ui.SceneVs.add_Click({ Start-SceneEdit 'VS Code JavaScript' })
    $script:ui.SceneIg.add_Click({ Start-SceneEdit 'Komentar IG ke Note' })
    $script:ui.SceneFull.add_Click({
        $cfg.width = 100; $cfg.height = 100; $cfg.lyricX = 0; $cfg.lyricY = 0
        try { Apply-Position; Save-Config; Sync-Settings; if ($script:scene) { Rebuild-Scene; Update-ScenePad } } catch { Write-Log "area penuh: $_" }
    })
    $script:ui.SceneReset.add_Click({
        $cfg.igX = 0; $cfg.igY = 0; $cfg.igSize = 100; $cfg.igHeight = 230
        try { Save-Config; Sync-Settings; if ($script:scene) { Set-SceneScale; Rebuild-Scene; Update-ScenePad } } catch { Write-Log "reset tampilan: $_" }
    })
    foreach ($n in $picLists.Keys) {
        $script:ui[$n].add_SelectionChanged({
            param($sender, $e)
            if ($script:loading -or $sender.SelectedIndex -lt 0) { return }
            $cfg[$picLists[$sender.Name]] = $sender.SelectedIndex
            try { Apply-Style; Update-PicOffset } catch { Write-Log "gambar: $_ $($_.ScriptStackTrace)" }
            Save-Config; Show-Preview
        })
    }
    $script:ui.WeightList.add_SelectionChanged({
        if ($script:loading -or $script:ui.WeightList.SelectedIndex -lt 0) { return }
        $cfg.weight = $script:ui.WeightList.SelectedIndex
        Apply-Style; Save-Config; Show-Preview
    })
    $script:ui.TextCase.add_SelectionChanged({
        if ($script:loading -or $script:ui.TextCase.SelectedIndex -lt 0) { return }
        $cfg.textCase = $script:ui.TextCase.SelectedIndex
        Save-Config; Show-Preview
    })
    $script:ui.AddFont.add_Click({
        try { Add-FontFiles } catch { $script:ui.FontStatus.Text = 'Gagal menambah font, cek error.log.'; Write-Log "tambah font: $_ $($_.ScriptStackTrace)" }
    })
    $script:ui.FontSearch.add_TextChanged({
        $query = ([string]$script:ui.FontSearch.Text).Trim()
        foreach ($item in $script:ui.Font.Items) {
            $item.Visibility = if (-not $query -or ([string]$item.Content).IndexOf($query, [StringComparison]::OrdinalIgnoreCase) -ge 0) { 'Visible' } else { 'Collapsed' }
        }
    })
    $script:ui.JumpGlowColor.add_Click({ Open-Wheel 'Cahaya huruf' })
    $script:ui.ShadowColor.add_Click({ Open-Wheel 'Bayangan teks' })
    $script:ui.PresetEco.add_Click({ Set-Fps 15 15 30 15 })
    $script:ui.PresetBalanced.add_Click({ Set-Fps 30 30 60 20 })
    $script:ui.PresetSmooth.add_Click({ Set-Fps 60 60 60 30 })
    $script:ui.MoveMode.add_SelectionChanged({
        if ($script:loading) { return }
        $cfg.moveMode = $script:ui.MoveMode.SelectedIndex
        $script:moveCount = [int]$cfg.moveEvery
        if (-not $script:editing) { Apply-Position }
        Save-Config; Show-Preview
    })
    $script:ui.Spots.add_SelectionChanged({
        if ($script:loading) { return }
        $cfg.spots = @(foreach ($item in $script:ui.Spots.SelectedItems) { $script:ui.Spots.Items.IndexOf($item) })
        Save-Config
    })
    $script:ui.TitleBar.add_MouseLeftButtonDown({ $script:settingsWin.DragMove() })
    $script:ui.Minimize.add_Click({ $script:settingsWin.WindowState = 'Minimized' })
    $script:ui.CloseWin.add_Click({ $script:settingsWin.Close() })
    $script:ui.Target.add_SelectionChanged({ if (-not $script:loading) { Show-Color (Get-TargetColor) } })
    $script:ui.Wheel.add_MouseLeftButtonDown({ param($sender, $e) [void]$sender.CaptureMouse(); Select-WheelPoint ($e.GetPosition($sender)) })
    $script:ui.Wheel.add_MouseMove({ param($sender, $e) if ($sender.IsMouseCaptured) { Select-WheelPoint ($e.GetPosition($sender)) } })
    $script:ui.Wheel.add_MouseLeftButtonUp({ param($sender, $e) $sender.ReleaseMouseCapture(); Save-Config; Show-Preview })
    $script:ui.Bright.add_ValueChanged({ if (-not $script:loading) { Apply-Hsv } })
    $script:ui.Hue.add_ValueChanged({ if (-not $script:loading) { $script:hue = $script:ui.Hue.Value; Apply-Hsv } })
    $script:ui.Sat.add_ValueChanged({ if (-not $script:loading) { $script:sat = $script:ui.Sat.Value / 100; Apply-Hsv } })
    $script:ui.Alpha.add_ValueChanged({ if (-not $script:loading) { Apply-Hsv } })
    $script:ui.ColorReset.add_Click({
        $key = Get-TargetKey
        if ($colorDefaults.ContainsKey($key)) { $cfg[$key] = $colorDefaults[$key] }
        Apply-Colors; Show-Color (Get-TargetColor); Save-Config; Show-Preview
    })
    $script:ui.Hex.add_KeyDown({
        param($sender, $e)
        if ($e.Key -eq 'Return' -and $sender.Text -match '^#?([0-9A-Fa-f]{6})$') { Set-TargetColor (ConvertTo-Color "#FF$($Matches[1])"); Save-Config }
    })
    $script:ui.Preview.add_Click({ Show-Preview })
    $script:ui.Edit.add_Click({ Switch-Edit })
    $script:ui.PngTuber.add_Click({ if (Get-Command Show-PtSettings -ErrorAction SilentlyContinue) { Show-PtSettings } })
    if ($script:editing) { $script:ui.Edit.Content = 'Kunci posisi (simpan)' }
    $script:ui.Reset.add_Click({ Reset-Position })
    try { Initialize-HotkeyPage $w } catch { Write-Log "shortcut page: $_ $($_.ScriptStackTrace)" }
    try { Initialize-Preview $w } catch { Write-Log "preview: $_ $($_.ScriptStackTrace)" }
    $w.add_Closed({ $script:settingsWin = $null; Schedule-Trim })
    $w.Show()
    [void]$w.Activate()
}

# ---------- Card buttons ----------
$cardUi.Prev.add_Click({ if ($script:session) { $null = $script:session.TrySkipPreviousAsync() }; Poke-Media })
$cardUi.Play.add_Click({ if ($script:session) { $null = $script:session.TryTogglePlayPauseAsync() }; Poke-Media })
$cardUi.NextSong.add_Click({ if ($script:session) { $null = $script:session.TrySkipNextAsync() }; Poke-Media })
$cardUi.Gear.add_Click({ Show-Settings })

# ---------- Tray icon and actions ----------
$tray = New-Object System.Windows.Forms.NotifyIcon
$iconFile = Join-Path $root 'app.ico'
$tray.Icon = if (Test-Path -LiteralPath $iconFile) { New-Object System.Drawing.Icon($iconFile) } else { [System.Drawing.SystemIcons]::Information }
$tray.Text = 'LyricOverlay'
$menu = New-Object System.Windows.Forms.ContextMenuStrip
Initialize-TrayTheme $menu
function Invoke-Action([int]$id) {
    switch ($id) {
        22 { Switch-Panel; return }
        25 { Show-Preview; return }
        27 { $cfg.cardAnim = ([int]$cfg.cardAnim + 1) % $cardChoices.CardAnim.Count; $info.Text = "Animasi kartu: $($cardChoices.CardAnim[[int]$cfg.cardAnim])" }
        23 { $i = [Array]::IndexOf($animNames, [string]$cfg.anim); $cfg.anim = $animNames[$(if ($i -le 0) { $animNames.Count - 1 } else { $i - 1 })]; $info.Text = "Animasi: $($cfg.anim)"; Show-Preview }
        24 { $cfg.anim = if ($cfg.anim -eq 'random') { 'auto' } else { 'random' }; $info.Text = $(if ($cfg.anim -eq 'random') { 'Animasi acak: nyala' } else { 'Animasi acak: mati' }); Show-Preview }
        26 { $fonts = @($fontMap.Keys); $cfg.font = [string]$fonts[([Array]::IndexOf($fonts, [string]$cfg.font) + 1) % $fonts.Count]; $info.Text = "Font: $($cfg.font)"; Apply-Style; Show-Preview }
        1 { $show = -not ($cfg.lyrics -or $cfg.card); $cfg.lyrics = $show; $cfg.card = $show }
        2 { $cfg.style = ([int]$cfg.style + 1) % $styles.Count; $cfg.font = ''; $cfg.color = $null; $cfg.colorFx = $null }
        3 { $cfg.preset = ([int]$cfg.preset + 1) % 3; $cfg.lyricX = $null; $cfg.lyricY = $null }
        4 { $cfg.offset = [Math]::Round([double]$cfg.offset - 0.25, 2) }
        5 { $cfg.offset = [Math]::Round([double]$cfg.offset + 0.25, 2) }
        6 { $cfg.size = [Math]::Max(24, [int]$cfg.size - 4) }
        7 { $cfg.size = [Math]::Min(90, [int]$cfg.size + 4) }
        8 { $cfg.shade = -not $cfg.shade }
        9 { [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown(); return }
        10 { Switch-Edit; return }
        11 { Show-Settings; return }
        12 { $cfg.card = -not $cfg.card }
        13 { $on = -not ($cfg.fxCode -or $cfg.fxShapes); $cfg.fxCode = $on; $cfg.fxShapes = $on }
        16 { $cfg.moveMode = ([int]$cfg.moveMode + 1) % $moveModes.Count; $script:moveCount = [int]$cfg.moveEvery; $info.Text = "Posisi: $($moveModes[$cfg.moveMode])"; Show-Preview }
        15 { $cfg.text3d = ([int]$cfg.text3d + 1) % $types3d.Count; $info.Text = "3D: $($types3d[$cfg.text3d])"; Show-Preview }
        17 { $cfg.hiMode = ([int]$cfg.hiMode + 1) % $hiModes.Count; $info.Text = "Highlight: $($hiModes[[int]$cfg.hiMode].name)"; Show-Preview }
        18 { $cfg.hiJump = ([int]$cfg.hiJump + 1) % $jumpStyles.Count; if ([int]$cfg.hiJump -gt 0 -and [int]$cfg.hiMode -eq 0) { $cfg.hiMode = 1 }; $info.Text = "Lompat: $($jumpStyles[[int]$cfg.hiJump])"; Show-Preview }
        19 { $cfg.pic = -not $cfg.pic; $info.Text = $(if ($cfg.pic) { 'Gambar lirik: nyala' } else { 'Gambar lirik: mati' }); Apply-Style; Show-Preview }
        20 { $cfg.picAnim = ([int]$cfg.picAnim + 1) % $picStyles.Count; $cfg.pic = $true; $info.Text = "Animasi gambar: $($picStyles[[int]$cfg.picAnim].name)"; Apply-Style; Show-Preview }
        21 { $cfg.autoColor = -not $cfg.autoColor; $info.Text = $(if ($cfg.autoColor) { 'Warna otomatis: nyala' } else { 'Warna otomatis: mati' }); Show-Preview }
        14 { $cfg.anim = $animNames[([Array]::IndexOf($animNames, [string]$cfg.anim) + 1) % $animNames.Count]; $info.Text = "Animasi: $($cfg.anim)"; Show-Preview }
    }
    Apply-Style
    if (-not $script:editing) { Apply-Position }
    Save-Config
    Sync-Settings
}
$entries = @(@(11, 'Pengaturan'), @(10, 'Atur / kunci posisi'), @(1, 'Tampil / sembunyi'), @(12, 'Kartu musik on/off'), @(19, 'Gambar lirik on/off'), @(2, 'Ganti gaya'), @(9, 'Keluar'))
foreach ($entry in $entries) {
    $item = $menu.Items.Add($entry[1])
    $item.Tag = $entry[0]
    $item.add_Click({ param($s, $e) Invoke-Action ([int]$s.Tag) })
}
$tray.ContextMenuStrip = $menu
$tray.add_DoubleClick({ Show-Settings })
$tray.Visible = $true

# ---------- Global hotkeys (Ctrl+Alt+...) ----------
# registered by Register-Hotkeys (Shortcuts.ps1) after all modules are loaded
$source = [System.Windows.Interop.HwndSource]::FromHwnd($handle)
$source.AddHook([System.Windows.Interop.HwndSourceHook] {
    param($hwnd, $msg, $wParam, $lParam, [ref]$handled)
    if ($msg -eq 0x0312 -and $wParam.ToInt32() -lt 100) { Invoke-Action $wParam.ToInt32(); $handled.Value = $true }
    [IntPtr]::Zero
})

# ---------- Timers ----------
# one quick extra poll (after a button press, or when the overlay is shown again)
function Poke-Media { if ($mediaTimer) { $mediaTimer.Interval = [TimeSpan]::FromMilliseconds(400) } }

# Nobody is listening for 20 seconds (and no settings / edit window is open): the endless
# decorations rest, and they start again by themselves as soon as music plays.
function Update-Sleep {
    $now = $script:uptime.ElapsedMilliseconds
    if ($script:playing -or $script:settingsWin -or $script:editing) { $script:quietSince = $now }
    $sleep = ($now - $script:quietSince) -gt 20000
    if ($sleep -eq $script:fxSleep) { return }
    $script:fxSleep = $sleep
    Update-Effects
    Apply-Motion
    Apply-PicMotion
    Apply-Colors
}

# runs on the draw timer: 50 ms while something is moving, 250 ms when nothing is
function Invoke-Draw {
    Update-Lyric
    $busy = $script:step -gt 0
    # the letter animations were tuned for steps of 50 ms: they keep that pace whatever the draw rate is
    if ($busy -and ($script:uptime.ElapsedMilliseconds - $script:lastDecode) -ge 40) { $script:lastDecode = $script:uptime.ElapsedMilliseconds; Update-Decode }
    if ($script:jumpLive -and (Update-JumpHold)) { Render-Text }
    if ($card.IsVisible) { Update-Card }
    if ($script:blurEnd -gt 0 -and $script:uptime.ElapsedMilliseconds -gt $script:blurEnd) { $stage.Effect = $null; $script:blurEnd = 0 }
    $wanted = if ($busy) { [Math]::Min(50, (Get-DrawMs)) } elseif (($script:playing -and $script:times.Length -gt 0 -and $window.IsVisible) -or $script:jumpLive) { Get-DrawMs } else { 250 }
    if ($drawTimer.Interval.TotalMilliseconds -ne $wanted) { $drawTimer.Interval = [TimeSpan]::FromMilliseconds($wanted) }
}

# give memory back to Windows now and then (and right after a song or the settings window is done)
function Trim-Memory {
    if ($null -eq $script:settingsWin) { $script:ui = @{} }
    try { [Native]::Trim() } catch { }
}
$script:trimTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:trimTimer.Interval = [TimeSpan]::FromSeconds(8)
$script:trimTimer.Add_Tick({ try { Trim-Memory } catch { }; $script:trimTimer.Interval = [TimeSpan]::FromSeconds(120) })
function Schedule-Trim { $script:trimTimer.Interval = [TimeSpan]::FromSeconds(5) }

$mediaTimer = New-Object System.Windows.Threading.DispatcherTimer
$mediaTimer.Interval = [TimeSpan]::FromMilliseconds(1000)
$mediaTimer.Add_Tick({
    try { Update-Media; Receive-Lyrics; Update-Sleep; Update-Genre } catch { Write-Log "media: $_" }
    $wait = if ($window.IsVisible -or $card.IsVisible) { 1000 } else { 2500 }
    if ($mediaTimer.Interval.TotalMilliseconds -ne $wait) { $mediaTimer.Interval = [TimeSpan]::FromMilliseconds($wait) }
})
$drawTimer = New-Object System.Windows.Threading.DispatcherTimer
$drawTimer.Interval = [TimeSpan]::FromMilliseconds(50)
$drawTimer.Add_Tick({ try { Invoke-Draw } catch { Write-Log "draw: $_" } })

Apply-Position
Apply-Style
Apply-Mode
try { . (Join-Path $root 'CardAnim.ps1') } catch { Write-Log "animasi kartu: $_ $($_.ScriptStackTrace)" }
try { . (Join-Path $root 'Shortcuts.ps1') } catch { Write-Log "shortcuts: $_ $($_.ScriptStackTrace)" }
try { . (Join-Path $root 'Preview.ps1') } catch { Write-Log "preview: $_ $($_.ScriptStackTrace)" }
try { Show-Settings } catch { Write-Log "settings window: $_ $($_.ScriptStackTrace)"; $script:settingsWin = $null }
try { . (Join-Path $root 'Panel.ps1') } catch { Write-Log "panel: $_ $($_.ScriptStackTrace)" }
try { . (Join-Path $root 'Extras.ps1') } catch { Write-Log "extras: $_ $($_.ScriptStackTrace)" }
try { . (Join-Path $root 'PngTuber.ps1') } catch { Write-Log "pngtuber: $_ $($_.ScriptStackTrace)" }
try { Register-Hotkeys; Update-HotkeyList } catch { Write-Log "hotkey: $_" }
$mediaTimer.Start()
$drawTimer.Start()
$script:trimTimer.Start()
[System.Windows.Threading.Dispatcher]::Run()
if ($script:cfgDirty) { Save-ConfigNow }

try { Unregister-Hotkeys } catch { }
$tray.Visible = $false
$tray.Dispose()
}
catch {
    Write-Log "fatal: $_ $($_.ScriptStackTrace)"
    [void][System.Windows.MessageBox]::Show("LyricOverlay gagal dijalankan:`n$_")
}
