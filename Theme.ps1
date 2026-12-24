# Theme.ps1 - one look for every app window (settings, PNGTuber, player panel, tray menu).
# Loaded by LyricOverlay.ps1 right after Apply-Theme. Needs: $cfg, ConvertTo-Color, Write-Log.

# ---------- presets: background, panel, accent ----------
$script:uiAutoName = 'Ikuti Windows'
$script:uiPresets = [ordered]@{
    'Gelap'    = '#FF111317', '#FF1A1D23', '#FF4C8DFF'
    'Midnight' = '#FF0B1020', '#FF131B33', '#FF7C9CFF'
    'Hitam'    = '#FF000000', '#FF0F0F11', '#FF30D158'
    'Nord'     = '#FF2E3440', '#FF3B4252', '#FF88C0D0'
    'Hutan'    = '#FF0E1915', '#FF15241E', '#FF3DDC97'
    'Mawar'    = '#FF1C1218', '#FF28191F', '#FFFF5FA2'
    'Senja'    = '#FF1A1410', '#FF251C16', '#FFFF8A3D'
    'Terang'   = '#FFF3F4F6', '#FFFFFFFF', '#FF2F6BFF'
    'Kertas'   = '#FFF5F0E6', '#FFFFFBF2', '#FFD9622B'
    'Mint'     = '#FFEBF4F0', '#FFFFFFFF', '#FF0E9F6E'
}
$script:uiAccents = '#FF4C8DFF', '#FF7C9CFF', '#FFA78BFA', '#FFFF5FA2', '#FFFF5A5A', '#FFFF8A3D', '#FFFFC247', '#FF3DDC97', '#FF30D158', '#FF22D3EE', '#FFD9622B', '#FF2F6BFF'
$script:uiRadii = @(@{ lg = 20; md = 16; sm = 10 }, @{ lg = 14; md = 10; sm = 8 }, @{ lg = 6; md = 3; sm = 2 })
$script:uiRadiusNames = 'Bulat', 'Sedang', 'Tajam'
$script:themed = New-Object System.Collections.ArrayList
$script:uiSig = ''
$script:uiPal = $null

function Get-WindowsLight {
    try { return ([int](Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop) -eq 1) } catch { return $false }
}
function Get-UiSig {
    $auto = if ($cfg.uiTheme -eq $script:uiAutoName) { [string](Get-WindowsLight) } else { '' }
    "$($cfg.uiTheme)|$($cfg.uiTop)|$($cfg.uiBottom)|$($cfg.uiAccent)|$($cfg.uiRadius)|$auto"
}
function Get-UiLum($c) { (0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B) / 255 }
function Get-UiMix($a, $b, [double]$t) {
    [System.Windows.Media.Color]::FromRgb([byte][Math]::Round($a.R + ($b.R - $a.R) * $t), [byte][Math]::Round($a.G + ($b.G - $a.G) * $t), [byte][Math]::Round($a.B + ($b.B - $a.B) * $t))
}
function Get-UiAlphaColor($c, [double]$alpha) { [System.Windows.Media.Color]::FromArgb([byte][Math]::Round(255 * $alpha), $c.R, $c.G, $c.B) }

# colours of the current theme (the auto theme follows the Windows light / dark setting)
function Get-UiBase {
    if ($cfg.uiTheme -eq $script:uiAutoName) {
        $p = $script:uiPresets[$(if (Get-WindowsLight) { 'Terang' } else { 'Gelap' })]
        return @($p[0], $p[1], [string]$cfg.uiAccent)
    }
    @([string]$cfg.uiTop, [string]$cfg.uiBottom, [string]$cfg.uiAccent)
}
function Get-UiPalette {
    $sig = Get-UiSig
    if ($script:uiPal -and $script:uiPalSig -eq $sig) { return $script:uiPal }
    $base = Get-UiBase
    $bg = ConvertTo-Color $base[0]; $sf = ConvertTo-Color $base[1]; $ac = ConvertTo-Color $base[2]
    $bg = [System.Windows.Media.Color]::FromRgb($bg.R, $bg.G, $bg.B)
    $sf = [System.Windows.Media.Color]::FromRgb($sf.R, $sf.G, $sf.B)
    $ac = [System.Windows.Media.Color]::FromRgb($ac.R, $ac.G, $ac.B)
    $light = (Get-UiLum $bg) -gt 0.5
    $ink = if ($light) { [System.Windows.Media.Color]::FromRgb(20, 23, 28) } else { [System.Windows.Media.Color]::FromRgb(243, 245, 248) }
    $onAccent = if ((Get-UiLum $ac) -gt 0.62) { [System.Windows.Media.Color]::FromRgb(16, 18, 22) } else { [System.Windows.Media.Color]::FromRgb(255, 255, 255) }
    $pal = [ordered]@{
        Bg = $bg; Surface = $sf
        Surface2 = (Get-UiMix $sf $ink 0.06); SurfaceHover = (Get-UiMix $sf $ink 0.12)
        Line = (Get-UiAlphaColor $ink 0.12); LineStrong = (Get-UiAlphaColor $ink 0.26)
        Text = $ink; TextDim = (Get-UiAlphaColor $ink 0.68); TextFaint = (Get-UiAlphaColor $ink 0.45)
        Accent = $ac; AccentSoft = (Get-UiAlphaColor $ac 0.18); AccentInk = $onAccent
        Danger = [System.Windows.Media.Color]::FromRgb(229, 72, 77)
    }
    $script:uiPal = $pal; $script:uiPalSig = $sig
    $pal
}
# '#AARRGGBB' text of a palette colour (for code that builds elements by hand)
function Get-UiHex([string]$key, [double]$alpha = 1) {
    $c = (Get-UiPalette)[$key]
    '#{0:X2}{1:X2}{2:X2}{3:X2}' -f [byte][Math]::Round($c.A * $alpha), $c.R, $c.G, $c.B
}
function Set-UiResources($win) {
    $pal = Get-UiPalette
    foreach ($k in @($pal.Keys)) {
        $brush = New-Object System.Windows.Media.SolidColorBrush($pal[$k])
        $brush.Freeze()
        $win.Resources.Remove($k)
        $win.Resources.Add($k, $brush.PSObject.BaseObject)
    }
    $i = [Math]::Max(0, [Math]::Min($script:uiRadii.Count - 1, [int]$cfg.uiRadius))
    $r = $script:uiRadii[$i]
    foreach ($pair in @(@('RadLg', $r.lg), @('RadMd', $r.md), @('RadSm', $r.sm))) {
        $win.Resources.Remove($pair[0])
        $win.Resources.Add($pair[0], (New-Object System.Windows.CornerRadius([double]$pair[1])).PSObject.BaseObject)
    }
}
function Register-Themed($win) {
    [void]$script:themed.Add($win)
    Set-UiResources $win
    $win.add_Closed({ param($s, $e) $script:themed.Remove($s) })
}
function Update-UiThemes {
    $sig = Get-UiSig
    if ($sig -eq $script:uiSig) { return }
    $script:uiSig = $sig
    foreach ($w in @($script:themed)) { try { Set-UiResources $w } catch { Write-Log "tema: $_" } }
    try { Update-TrayTheme } catch { Write-Log "tema tray: $_" }
    $script:panelShown = ''
}
function Set-UiTheme([string]$name) {
    $key = if ($name -eq $script:uiAutoName) { $(if (Get-WindowsLight) { 'Terang' } else { 'Gelap' }) } else { $name }
    $p = $script:uiPresets[$key]
    if ($null -eq $p) { return }
    $cfg.uiTheme = $name
    $cfg.uiTop = $p[0]; $cfg.uiBottom = $p[1]; $cfg.uiAccent = $p[2]
    Apply-Theme; Save-Config
}

# ---------- tray menu (WinForms) in the same colours ----------
try {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System.Drawing;
using System.Windows.Forms;
public class LoMenuColors : ProfessionalColorTable {
    public Color Bg = Color.FromArgb(26, 29, 35);
    public Color Hover = Color.FromArgb(44, 48, 56);
    public Color Line = Color.FromArgb(60, 64, 72);
    public override Color ToolStripDropDownBackground { get { return Bg; } }
    public override Color ImageMarginGradientBegin { get { return Bg; } }
    public override Color ImageMarginGradientMiddle { get { return Bg; } }
    public override Color ImageMarginGradientEnd { get { return Bg; } }
    public override Color MenuBorder { get { return Line; } }
    public override Color MenuItemBorder { get { return Hover; } }
    public override Color MenuItemSelected { get { return Hover; } }
    public override Color MenuItemSelectedGradientBegin { get { return Hover; } }
    public override Color MenuItemSelectedGradientEnd { get { return Hover; } }
    public override Color MenuItemPressedGradientBegin { get { return Hover; } }
    public override Color MenuItemPressedGradientMiddle { get { return Hover; } }
    public override Color MenuItemPressedGradientEnd { get { return Hover; } }
    public override Color SeparatorDark { get { return Line; } }
    public override Color SeparatorLight { get { return Line; } }
}
'@
} catch { Write-Log "tema tray: $_" }
$script:trayMenu = $null
$script:trayColors = $null
function ConvertTo-DrawColor($c) { [System.Drawing.Color]::FromArgb(255, $c.R, $c.G, $c.B) }
function Update-TrayTheme {
    if ($null -eq $script:trayMenu -or $null -eq $script:trayColors) { return }
    $pal = Get-UiPalette
    $t = $script:trayColors
    $t.Bg = ConvertTo-DrawColor $pal.Surface
    $t.Hover = ConvertTo-DrawColor $pal.SurfaceHover
    $t.Line = ConvertTo-DrawColor (Get-UiMix $pal.Surface $pal.Text 0.2)
    $script:trayMenu.BackColor = $t.Bg
    $script:trayMenu.ForeColor = ConvertTo-DrawColor $pal.Text
    $script:trayMenu.Invalidate()
}
function Initialize-TrayTheme($menu) {
    try {
        $script:trayMenu = $menu
        $script:trayColors = New-Object LoMenuColors
        $renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer($script:trayColors)
        $renderer.RoundedEdges = $false
        $menu.Renderer = $renderer
        $menu.ShowImageMargin = $false
        $menu.Font = New-Object System.Drawing.Font('Segoe UI', 10.5)
        Update-TrayTheme
    } catch { Write-Log "tema tray: $_"; $script:trayColors = $null }
}

# ---------- shared styles: placed inside every window's Resources ----------
$uiStylesBody = @'
<SolidColorBrush x:Key="Bg" Color="#FF111317"/>
<SolidColorBrush x:Key="Surface" Color="#FF1A1D23"/>
<SolidColorBrush x:Key="Surface2" Color="#FF23262D"/>
<SolidColorBrush x:Key="SurfaceHover" Color="#FF2C3038"/>
<SolidColorBrush x:Key="Line" Color="#1FF3F5F8"/>
<SolidColorBrush x:Key="LineStrong" Color="#42F3F5F8"/>
<SolidColorBrush x:Key="Text" Color="#FFF3F5F8"/>
<SolidColorBrush x:Key="TextDim" Color="#ADF3F5F8"/>
<SolidColorBrush x:Key="TextFaint" Color="#73F3F5F8"/>
<SolidColorBrush x:Key="Accent" Color="#FF4C8DFF"/>
<SolidColorBrush x:Key="AccentSoft" Color="#2E4C8DFF"/>
<SolidColorBrush x:Key="AccentInk" Color="#FFFFFFFF"/>
<SolidColorBrush x:Key="Danger" Color="#FFE5484D"/>
<CornerRadius x:Key="RadLg">20</CornerRadius>
<CornerRadius x:Key="RadMd">16</CornerRadius>
<CornerRadius x:Key="RadSm">10</CornerRadius>

<Style x:Key="NavIcon" TargetType="TextBlock">
  <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
  <Setter Property="FontSize" Value="16"/>
  <Setter Property="Width" Value="30"/>
  <Setter Property="VerticalAlignment" Value="Center"/>
  <Style.Triggers>
    <DataTrigger Binding="{Binding IsSelected, RelativeSource={RelativeSource AncestorType=TabItem}}" Value="True">
      <Setter Property="Foreground" Value="{DynamicResource Accent}"/>
    </DataTrigger>
  </Style.Triggers>
</Style>

<Style x:Key="Head" TargetType="TextBlock">
  <Setter Property="FontSize" Value="14.5"/>
  <Setter Property="FontWeight" Value="SemiBold"/>
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
  <Setter Property="Margin" Value="0,0,0,12"/>
  <Setter Property="TextWrapping" Value="Wrap"/>
</Style>
<Style x:Key="Sub" TargetType="TextBlock">
  <Setter Property="FontSize" Value="12"/>
  <Setter Property="Foreground" Value="{DynamicResource TextDim}"/>
  <Setter Property="TextWrapping" Value="Wrap"/>
  <Setter Property="Margin" Value="0,10,0,2"/>
</Style>
<Style x:Key="Hint" TargetType="TextBlock">
  <Setter Property="FontSize" Value="12"/>
  <Setter Property="Foreground" Value="{DynamicResource TextDim}"/>
  <Setter Property="TextWrapping" Value="Wrap"/>
  <Setter Property="Margin" Value="0,10,0,0"/>
  <Setter Property="LineHeight" Value="18"/>
</Style>
<Style x:Key="PageTitle" TargetType="TextBlock">
  <Setter Property="FontSize" Value="24"/>
  <Setter Property="FontWeight" Value="SemiBold"/>
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
</Style>
<Style x:Key="PageSub" TargetType="TextBlock">
  <Setter Property="FontSize" Value="13"/>
  <Setter Property="Foreground" Value="{DynamicResource TextDim}"/>
  <Setter Property="Margin" Value="0,4,0,0"/>
  <Setter Property="TextWrapping" Value="Wrap"/>
</Style>

<Style x:Key="CardBox" TargetType="Border">
  <Setter Property="Background" Value="{DynamicResource Surface}"/>
  <Setter Property="BorderBrush" Value="{DynamicResource Line}"/>
  <Setter Property="BorderThickness" Value="1"/>
  <Setter Property="CornerRadius" Value="{DynamicResource RadMd}"/>
  <Setter Property="Padding" Value="20,18"/>
  <Setter Property="Margin" Value="0,0,0,12"/>
</Style>

<Style x:Key="ScrollThumb" TargetType="Thumb">
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Thumb">
        <Border x:Name="T" Background="{DynamicResource LineStrong}" CornerRadius="3" Margin="3,0"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{DynamicResource TextFaint}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{DynamicResource TextDim}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="ScrollPage" TargetType="RepeatButton">
  <Setter Property="Focusable" Value="False"/>
  <Setter Property="IsTabStop" Value="False"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style TargetType="ScrollBar">
  <Setter Property="Width" Value="10"/>
  <Setter Property="MinWidth" Value="10"/>
  <Setter Property="Background" Value="Transparent"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ScrollBar">
        <Grid Background="Transparent">
          <Track x:Name="PART_Track" IsDirectionReversed="True">
            <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Style="{StaticResource ScrollPage}"/></Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Style="{StaticResource ScrollPage}"/></Track.IncreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource ScrollThumb}"/></Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="CheckBox">
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
  <Setter Property="Margin" Value="0,9,0,0"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="CheckBox">
        <Grid Background="Transparent">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Border x:Name="Track" Width="40" Height="22" CornerRadius="11" Background="{DynamicResource SurfaceHover}" BorderBrush="{DynamicResource LineStrong}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Knob" Width="14" Height="14" Fill="{DynamicResource TextDim}" HorizontalAlignment="Left" Margin="3,0"/>
          </Border>
          <ContentPresenter Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center">
            <ContentPresenter.Resources>
              <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style>
            </ContentPresenter.Resources>
          </ContentPresenter>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Track" Property="Background" Value="{DynamicResource Accent}"/>
            <Setter TargetName="Track" Property="BorderBrush" Value="{DynamicResource Accent}"/>
            <Setter TargetName="Knob" Property="HorizontalAlignment" Value="Right"/>
            <Setter TargetName="Knob" Property="Fill" Value="{DynamicResource AccentInk}"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="Slider">
  <Setter Property="Height" Value="26"/>
  <Setter Property="Margin" Value="0,2,0,0"/>
  <Setter Property="IsMoveToPointEnabled" Value="True"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Slider">
        <Grid Background="Transparent">
          <Border Height="6" CornerRadius="3" Background="{DynamicResource SurfaceHover}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton>
              <RepeatButton Command="Slider.DecreaseLarge">
                <RepeatButton.Template>
                  <ControlTemplate TargetType="RepeatButton">
                    <Grid Background="Transparent"><Border Height="6" CornerRadius="3" Background="{DynamicResource Accent}"/></Grid>
                  </ControlTemplate>
                </RepeatButton.Template>
              </RepeatButton>
            </Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton>
              <RepeatButton Command="Slider.IncreaseLarge">
                <RepeatButton.Template>
                  <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
                </RepeatButton.Template>
              </RepeatButton>
            </Track.IncreaseRepeatButton>
            <Track.Thumb>
              <Thumb>
                <Thumb.Template>
                  <ControlTemplate TargetType="Thumb">
                    <Ellipse Width="18" Height="18" Fill="#FFFFFFFF" Stroke="{DynamicResource Accent}" StrokeThickness="5"/>
                  </ControlTemplate>
                </Thumb.Template>
              </Thumb>
            </Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="TextBox">
  <Setter Property="Background" Value="{DynamicResource Surface2}"/>
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
  <Setter Property="CaretBrush" Value="{DynamicResource Text}"/>
  <Setter Property="SelectionBrush" Value="{DynamicResource Accent}"/>
  <Setter Property="BorderBrush" Value="{DynamicResource Line}"/>
  <Setter Property="BorderThickness" Value="1"/>
  <Setter Property="Padding" Value="10,7"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="TextBox">
        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="{DynamicResource RadSm}" Padding="{TemplateBinding Padding}">
          <ScrollViewer x:Name="PART_ContentHost" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="Button">
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="{DynamicResource Surface2}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="{DynamicResource RadSm}" Padding="16,9">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bg" Property="Background" Value="{DynamicResource SurfaceHover}"/>
            <Setter TargetName="Bg" Property="BorderBrush" Value="{DynamicResource LineStrong}"/>
          </Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bg" Property="Background" Value="{DynamicResource LineStrong}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="PrimaryButton" TargetType="Button">
  <Setter Property="Foreground" Value="{DynamicResource AccentInk}"/>
  <Setter Property="FontWeight" Value="SemiBold"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="{DynamicResource Accent}" CornerRadius="{DynamicResource RadSm}" Padding="18,9">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bg" Property="Opacity" Value="0.72"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="GhostButton" TargetType="Button">
  <Setter Property="Foreground" Value="{DynamicResource TextDim}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="Transparent" CornerRadius="{DynamicResource RadSm}" Padding="14,9">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bg" Property="Background" Value="{DynamicResource SurfaceHover}"/>
            <Setter Property="Foreground" Value="{DynamicResource Text}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="WinButton" TargetType="Button">
  <Setter Property="Foreground" Value="{DynamicResource TextDim}"/>
  <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
  <Setter Property="FontSize" Value="10"/>
  <Setter Property="Width" Value="40"/>
  <Setter Property="Height" Value="32"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="Transparent" CornerRadius="{DynamicResource RadSm}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bg" Property="Background" Value="{DynamicResource SurfaceHover}"/>
            <Setter Property="Foreground" Value="{DynamicResource Text}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="CloseButton" TargetType="Button" BasedOn="{StaticResource WinButton}">
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="Transparent" CornerRadius="{DynamicResource RadSm}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bg" Property="Background" Value="{DynamicResource Danger}"/>
            <Setter Property="Foreground" Value="#FFFFFFFF"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="ListBox">
  <Setter Property="Background" Value="Transparent"/>
  <Setter Property="BorderThickness" Value="0"/>
  <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
  <Setter Property="ItemsPanel">
    <Setter.Value><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></Setter.Value>
  </Setter>
</Style>
<Style TargetType="ListBoxItem">
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="Chip" Background="{DynamicResource Surface2}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="{DynamicResource RadSm}" Padding="13,7" Margin="0,0,6,6">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center">
            <ContentPresenter.Resources>
              <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="TextAlignment" Value="Center"/></Style>
            </ContentPresenter.Resources>
          </ContentPresenter>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Chip" Property="Background" Value="{DynamicResource SurfaceHover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True">
            <Setter TargetName="Chip" Property="Background" Value="{DynamicResource AccentSoft}"/>
            <Setter TargetName="Chip" Property="BorderBrush" Value="{DynamicResource Accent}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="ThemeTile" TargetType="ListBoxItem">
  <Setter Property="Foreground" Value="{DynamicResource Text}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="Ring" BorderBrush="Transparent" BorderThickness="2" CornerRadius="{DynamicResource RadMd}" Padding="6" Margin="0,0,8,8" Background="Transparent">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="Background" Value="{DynamicResource Surface2}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="ProgressBar">
  <Setter Property="Height" Value="6"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" Background="{DynamicResource LineStrong}" CornerRadius="3"/>
          <Border x:Name="PART_Indicator" Background="{DynamicResource Accent}" CornerRadius="3" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="TabControl">
  <Setter Property="Background" Value="Transparent"/>
  <Setter Property="BorderThickness" Value="0"/>
  <Setter Property="Padding" Value="0"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="TabControl">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="220"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Border BorderBrush="{DynamicResource Line}" BorderThickness="0,0,1,0">
            <ScrollViewer VerticalScrollBarVisibility="Auto" Focusable="False">
              <StackPanel IsItemsHost="True" Margin="0,6,0,12"/>
            </ScrollViewer>
          </Border>
          <ContentPresenter x:Name="PART_SelectedContentHost" Grid.Column="1" ContentSource="SelectedContent" Margin="{TemplateBinding Padding}"/>
        </Grid>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style TargetType="TabItem">
  <Setter Property="Foreground" Value="{DynamicResource TextDim}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="TabItem">
        <Grid Margin="10,1,10,1" SnapsToDevicePixels="True">
          <Border x:Name="Pill" Height="36" Padding="14,0" CornerRadius="{DynamicResource RadSm}" Background="Transparent">
            <ContentPresenter ContentSource="Header" VerticalAlignment="Center"/>
          </Border>
          <Border x:Name="Bar" Width="3" Height="16" CornerRadius="2" Background="{DynamicResource Accent}" HorizontalAlignment="Left" VerticalAlignment="Center" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Pill" Property="Background" Value="{DynamicResource SurfaceHover}"/>
            <Setter Property="Foreground" Value="{DynamicResource Text}"/>
          </Trigger>
          <Trigger Property="IsSelected" Value="True">
            <Setter TargetName="Pill" Property="Background" Value="{DynamicResource AccentSoft}"/>
            <Setter TargetName="Bar" Property="Visibility" Value="Visible"/>
            <Setter Property="Foreground" Value="{DynamicResource Text}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="NavSection" TargetType="TabItem">
  <Setter Property="IsEnabled" Value="False"/>
  <Setter Property="Focusable" Value="False"/>
  <Setter Property="IsTabStop" Value="False"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="TabItem">
        <TextBlock Text="{TemplateBinding Header}" Margin="24,12,10,5" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource TextFaint}"/>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
'@

# ---------- builders used by the Tema page of the settings window ----------
function New-ThemeTile($win, [string]$name) {
    if ($name -eq $script:uiAutoName) { $a = $script:uiPresets['Gelap']; $b = $script:uiPresets['Terang'] } else { $a = $script:uiPresets[$name]; $b = $a }
    $x = @"
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="104" Height="64">
  <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
  <Border CornerRadius="8,0,0,8" Background="$($a[0])"/>
  <Border Grid.Column="1" CornerRadius="0,8,8,0" Background="$($b[0])"/>
  <Border Margin="8,10,0,26" CornerRadius="5,0,0,5" Background="$($a[1])"/>
  <Border Grid.Column="1" Margin="0,10,8,26" CornerRadius="0,5,5,0" Background="$($b[1])"/>
  <Border Width="28" Height="6" CornerRadius="3" Background="$($a[2])" HorizontalAlignment="Left" VerticalAlignment="Bottom" Margin="12,0,0,11"/>
  <Ellipse Width="8" Height="8" Fill="$($a[2])" HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,12,10"/>
  <Border CornerRadius="8" BorderBrush="#33808080" BorderThickness="1"/>
</Grid>
"@
    $preview = [System.Windows.Markup.XamlReader]::Parse($x)
    $label = New-Object System.Windows.Controls.TextBlock
    $label.Text = $name; $label.FontSize = 12; $label.HorizontalAlignment = 'Center'; $label.Margin = '0,6,0,0'
    $box = New-Object System.Windows.Controls.StackPanel
    [void]$box.Children.Add($preview); [void]$box.Children.Add($label)
    $item = New-Object System.Windows.Controls.ListBoxItem
    $item.Style = $win.FindResource('ThemeTile')
    $item.Tag = $name
    $item.Content = $box
    $item
}
function Update-AccentDots($panel) {
    $cur = if ([string]$cfg.uiAccent -match '([0-9A-Fa-f]{6})$') { $Matches[1].ToUpper() } else { '' }
    foreach ($d in $panel.Children) {
        $mine = if ([string]$d.Tag -match '([0-9A-Fa-f]{6})$') { $Matches[1].ToUpper() } else { '' }
        if ($mine -eq $cur) { $d.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'Text') }
        else { $d.ClearValue([System.Windows.Shapes.Shape]::StrokeProperty) }
    }
}
function Add-AccentDots($panel) {
    foreach ($hex in $script:uiAccents) {
        $dot = New-Object System.Windows.Shapes.Ellipse
        $dot.Width = 30; $dot.Height = 30; $dot.StrokeThickness = 3; $dot.Margin = '0,0,10,10'; $dot.Cursor = 'Hand'; $dot.Tag = $hex
        $dot.Fill = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $hex)
        $dot.add_MouseLeftButtonDown({ param($s, $e) $cfg.uiAccent = [string]$s.Tag; Apply-Theme; Save-Config; Update-AccentDots $script:ui.AccentSwatches })
        [void]$panel.Children.Add($dot)
    }
    Update-AccentDots $panel
}
# selection of the theme list follows the saved theme (none when the colours are custom)
function Sync-ThemeList($list) {
    $list.SelectedItem = $null
    foreach ($item in $list.Items) { if ([string]$item.Tag -eq [string]$cfg.uiTheme) { $list.SelectedItem = $item } }
}
