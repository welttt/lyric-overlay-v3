# Player panel (Ctrl+Alt+M): lyrics list, controls and the Spotify queue. Loaded by LyricOverlay.ps1
$spFile = Join-Path $root 'spotify.json'
$script:sp = @{ clientId = ''; refresh = ''; access = ''; expires = [DateTime]::MinValue; task = $null; done = $null; listen = $null; accept = $null; verifier = ''; state = ''; next = [DateTime]::MinValue; song = '' }
$redirect = 'http://127.0.0.1:8898/callback'
try { if (Test-Path -LiteralPath $spFile) { $j = Get-Content -LiteralPath $spFile -Raw | ConvertFrom-Json; $script:sp.clientId = [string]$j.clientId; $script:sp.refresh = [string]$j.refresh } } catch { Write-Log "spotify.json: $_" }
function Save-Spotify { @{ clientId = $script:sp.clientId; refresh = $script:sp.refresh } | ConvertTo-Json | Set-Content -LiteralPath $spFile }

[xml]$px = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Width="452" Height="552" WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True" ShowInTaskbar="False"
  FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13" Foreground="{DynamicResource Text}">
 <Window.Resources>
$uiStylesBody
  <Style x:Key="IconButton" TargetType="Button">
   <Setter Property="Foreground" Value="{DynamicResource TextDim}"/><Setter Property="Cursor" Value="Hand"/>
   <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/><Setter Property="FontSize" Value="16"/>
   <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
    <Border x:Name="Bg" Background="Transparent" CornerRadius="22" Width="44" Height="44"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
    <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="{DynamicResource SurfaceHover}"/><Setter Property="Foreground" Value="{DynamicResource Text}"/></Trigger></ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style x:Key="PlayButton" TargetType="Button">
   <Setter Property="Foreground" Value="{DynamicResource AccentInk}"/><Setter Property="Cursor" Value="Hand"/>
   <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/><Setter Property="FontSize" Value="18"/>
   <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
    <Border x:Name="Bg" Background="{DynamicResource Accent}" CornerRadius="26" Width="52" Height="52"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
    <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Opacity" Value="0.88"/></Trigger></ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
 </Window.Resources>
 <Grid Margin="16">
  <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}"><Border.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="24" ShadowDepth="4" Direction="270" Opacity="0.5" Color="#FF000000"/></Border.Effect></Border>
  <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}" BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="20">
  <DockPanel>
   <DockPanel DockPanel.Dock="Top">
    <Border x:Name="Art" Width="64" Height="64" CornerRadius="{DynamicResource RadSm}" Background="{DynamicResource Surface2}"/>
    <Button x:Name="Close" DockPanel.Dock="Right" Style="{StaticResource WinButton}" Content="&#xE8BB;" VerticalAlignment="Top"/>
    <Button x:Name="Menu" DockPanel.Dock="Right" Style="{StaticResource WinButton}" Content="&#xE700;" VerticalAlignment="Top" Margin="0,0,2,0"/>
    <StackPanel Margin="14,0,8,0" VerticalAlignment="Center">
     <TextBlock x:Name="Title" FontSize="16" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
     <TextBlock x:Name="Artist" Foreground="{DynamicResource TextDim}" TextTrimming="CharacterEllipsis"/></StackPanel>
   </DockPanel>
   <StackPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
    <Grid Height="5" Margin="0,4,0,0"><Border Background="{DynamicResource LineStrong}" CornerRadius="3"/><Border x:Name="Bar" Background="{DynamicResource Accent}" CornerRadius="3" HorizontalAlignment="Left" Width="0"/></Grid>
    <TextBlock x:Name="Time" Foreground="{DynamicResource TextFaint}" FontSize="11" HorizontalAlignment="Right" Margin="0,6,0,4"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
     <Button x:Name="Prev" Style="{StaticResource IconButton}" Content="&#xE892;"/><Button x:Name="Play" Style="{StaticResource PlayButton}" Content="&#xE768;" Margin="18,0"/><Button x:Name="Skip" Style="{StaticResource IconButton}" Content="&#xE893;"/></StackPanel>
   </StackPanel>
   <Grid Margin="0,14">
    <StackPanel x:Name="Lyrics" VerticalAlignment="Center"/>
    <DockPanel x:Name="QueueView" Visibility="Collapsed">
     <StackPanel x:Name="Login" DockPanel.Dock="Top">
      <TextBlock Style="{StaticResource Hint}" Margin="0" Text="Tempel Client ID Spotify, lalu klik ikon sambung. Caranya ada di BACA-SAYA.txt."/>
      <DockPanel Margin="0,10"><Button x:Name="Connect" DockPanel.Dock="Right" Style="{StaticResource WinButton}" FontSize="14" Content="&#xE71B;" Margin="6,0,0,0"/><TextBox x:Name="ClientId" VerticalAlignment="Center"/></DockPanel></StackPanel>
     <TextBlock x:Name="Status" DockPanel.Dock="Top" Foreground="{DynamicResource Accent}" TextWrapping="Wrap" Margin="0,0,0,6"/>
     <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel x:Name="Queue"/></ScrollViewer>
    </DockPanel>
   </Grid>
  </DockPanel>
  </Border>
 </Grid>
</Window>
"@
$panel = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $px))
Register-Themed $panel
$pu = @{}
foreach ($n in 'Art','Close','Menu','Title','Artist','Bar','Time','Prev','Play','Skip','Lyrics','QueueView','Login','Connect','ClientId','Status','Queue') { $pu[$n] = $panel.FindName($n) }
$pu.ClientId.Text = $script:sp.clientId

function New-Row([string]$text, [double]$size, [string]$color) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontSize = $size; $t.TextWrapping = 'Wrap'; $t.TextAlignment = 'Center'; $t.Margin = '0,5'
    $t.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($color))
    $t
}
# one web request at a time, never blocking the overlay
function Start-Web([string]$url, [string]$form, [scriptblock]$done) {
    $w = New-Object System.Net.WebClient
    $w.Encoding = [Text.Encoding]::UTF8
    if ($form) { $w.Headers['Content-Type'] = 'application/x-www-form-urlencoded'; $script:sp.task = $w.UploadStringTaskAsync([uri]$url, $form) }
    else { $w.Headers['Authorization'] = "Bearer $($script:sp.access)"; $script:sp.task = $w.DownloadStringTaskAsync([uri]$url) }
    $script:sp.done = $done
}
function Get-Token([string]$grant) {
    Start-Web 'https://accounts.spotify.com/api/token' "client_id=$($script:sp.clientId)&$grant" {
        param($r)
        $script:sp.access = $r.access_token
        $script:sp.expires = [DateTime]::Now.AddSeconds([int]$r.expires_in - 60)
        if ($r.refresh_token) { $script:sp.refresh = $r.refresh_token; Save-Spotify }
        $script:sp.next = [DateTime]::MinValue
    }
}
function ConvertTo-Base64Url([byte[]]$b) { [Convert]::ToBase64String($b).TrimEnd('=').Replace('+', '-').Replace('/', '_') }
function Connect-Spotify {
    $script:sp.clientId = $pu.ClientId.Text.Trim()
    if ($script:sp.clientId -notmatch '^[0-9a-zA-Z]{20,}$') { $pu.Status.Text = 'Client ID belum benar.'; return }
    Save-Spotify
    $bytes = New-Object byte[] 48
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $script:sp.verifier = ConvertTo-Base64Url $bytes
    $script:sp.state = [guid]::NewGuid().ToString('N')
    $hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::ASCII.GetBytes($script:sp.verifier))
    if ($script:sp.listen) { $script:sp.listen.Stop() }
    $script:sp.listen = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 8898)
    $script:sp.listen.Start()
    $script:sp.accept = $script:sp.listen.AcceptTcpClientAsync()
    $scope = [uri]::EscapeDataString('user-read-currently-playing user-read-playback-state')
    Start-Process "https://accounts.spotify.com/authorize?response_type=code&client_id=$($script:sp.clientId)&scope=$scope&redirect_uri=$([uri]::EscapeDataString($redirect))&state=$($script:sp.state)&code_challenge_method=S256&code_challenge=$(ConvertTo-Base64Url $hash)"
    $pu.Status.Text = 'Setujui di browser...'
}
function Receive-Login {
    if (-not $script:sp.accept -or -not $script:sp.accept.IsCompleted) { return }
    $client = $script:sp.accept.Result; $script:sp.accept = $null
    $stream = $client.GetStream(); $stream.ReadTimeout = 2000
    $line = (New-Object IO.StreamReader($stream)).ReadLine()
    $ok = $line -match 'code=([^& ]+)' ; $code = if ($ok) { $Matches[1] } else { '' }
    $ok = $ok -and $line.Contains("state=$($script:sp.state)")
    $reply = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`nConnection: close`r`n`r`nSelesai. Tutup tab ini.")
    $stream.Write($reply, 0, $reply.Length); $client.Close(); $script:sp.listen.Stop(); $script:sp.listen = $null
    if ($ok) { Get-Token "grant_type=authorization_code&code=$code&redirect_uri=$([uri]::EscapeDataString($redirect))&code_verifier=$($script:sp.verifier)" }
    else { $pu.Status.Text = 'Login dibatalkan.' }
}
function Show-Queue($r) {
    $pu.Queue.Children.Clear()
    $i = 0
    foreach ($item in @($r.queue)) {
        if (-not $item) { continue }
        $i++
        $by = if ($item.artists) { @($item.artists | ForEach-Object { $_.name }) -join ', ' } else { $item.show.name }
        [void]$pu.Queue.Children.Add((New-Row "$i. $($item.name) - $by" 14 (Get-UiHex 'Text')))
    }
    $pu.Status.Text = if ($i) { 'Berikutnya di Spotify' } else { 'Antrean kosong, atau Spotify sedang tidak memutar.' }
}
function Update-Spotify {
    Receive-Login
    $t = $script:sp.task
    if ($t) {
        if (-not $t.IsCompleted) { return }
        $script:sp.task = $null
        if ($t.IsFaulted) {
            $code = 0; try { $code = [int]$t.Exception.GetBaseException().Response.StatusCode } catch {}
            $script:sp.access = ''; $script:sp.next = [DateTime]::Now.AddSeconds(30)
            if ($code -eq 400) { $script:sp.refresh = ''; Save-Spotify }
            $pu.Status.Text = if ($code -eq 403) { 'Ditolak Spotify (403): akun pemilik app harus Premium.' } elseif ($code -eq 429) { 'Terlalu sering meminta, coba lagi sebentar.' } else { "Gagal terhubung ($code)." }
        } else { & $script:sp.done ($t.Result | ConvertFrom-Json) }
        return
    }
    $pu.Login.Visibility = if ($script:sp.refresh) { 'Collapsed' } else { 'Visible' }
    if (-not $script:sp.refresh -or $pu.QueueView.Visibility -ne 'Visible') { return }
    if ($script:sp.song -ne $script:songKey) { $script:sp.song = $script:songKey; $script:sp.next = [DateTime]::Now.AddSeconds(1) }
    if ([DateTime]::Now -lt $script:sp.next) { return }
    if (-not $script:sp.access -or [DateTime]::Now -ge $script:sp.expires) { Get-Token "grant_type=refresh_token&refresh_token=$($script:sp.refresh)"; return }
    $script:sp.next = [DateTime]::Now.AddSeconds(15)
    Start-Web 'https://api.spotify.com/v1/me/player/queue' '' { param($r) Show-Queue $r }
}
$script:panelShown = ''
function Update-Panel {
    Update-Spotify
    $pu.Title.Text = $cardUi.Title.Text; $pu.Artist.Text = $cardUi.Artist.Text; $pu.Art.Background = $cardUi.Art.Background
    $pos = $script:basePos; if ($script:playing) { $pos += $script:clock.Elapsed.TotalSeconds }
    $ratio = if ($script:duration -gt 0) { [Math]::Max(0, [Math]::Min(1, $pos / $script:duration)) } else { 0 }
    $pu.Bar.Width = 380 * $ratio
    $pu.Time.Text = "$(Format-Time ($ratio * $script:duration)) / $(Format-Time $script:duration)"
    $pu.Play.Content = [string][char]$(if ($script:playing) { 0xE769 } else { 0xE768 })
    # own line index, so the list also works while the overlay lyrics are hidden
    $i = -1; while ($i + 1 -lt $script:times.Length -and $script:times[$i + 1] -le $pos + [double]$cfg.offset) { $i++ }
    $key = "$($script:songKey)|$i|$($script:times.Length)"
    if ($key -eq $script:panelShown) { return }
    $script:panelShown = $key
    $pu.Lyrics.Children.Clear()
    if ($script:times.Length -eq 0) { [void]$pu.Lyrics.Children.Add((New-Row 'Lirik belum tersedia' 15 (Get-UiHex 'TextFaint'))); return }
    for ($k = $i - 2; $k -le $i + 3; $k++) {
        $text = if ($k -ge 0 -and $k -lt $script:texts.Length) { $script:texts[$k] } else { ' ' }
        $row = if ($k -eq $i) { New-Row $text 21 (Get-UiHex 'Accent') } else { New-Row $text 17 $(if ([Math]::Abs($k - $i) -eq 1) { Get-UiHex 'Text' 0.8 } else { Get-UiHex 'Text' 0.4 }) }
        if ($k -eq $i) { $row.FontWeight = 'SemiBold' }
        [void]$pu.Lyrics.Children.Add($row)
    }
}
$panelTimer = New-Object System.Windows.Threading.DispatcherTimer
$panelTimer.Interval = [TimeSpan]::FromMilliseconds(300)
$panelTimer.Add_Tick({ try { Update-Panel } catch { Write-Log "panel: $_ $($_.ScriptStackTrace)" } })
function Switch-Panel {
    if ($panel.IsVisible) { $panel.Hide(); $panelTimer.Stop() } else { $panel.Show(); $panelTimer.Start() }
}
$panel.add_MouseLeftButtonDown({ try { $panel.DragMove() } catch {} })
$pu.Close.add_Click({ Switch-Panel })
$pu.Menu.add_Click({
    $q = $pu.QueueView.Visibility -ne 'Visible'
    $pu.QueueView.Visibility = if ($q) { 'Visible' } else { 'Collapsed' }
    $pu.Lyrics.Visibility = if ($q) { 'Collapsed' } else { 'Visible' }
    $script:sp.next = [DateTime]::MinValue
})
$pu.Connect.add_Click({ try { Connect-Spotify } catch { $pu.Status.Text = 'Gagal membuka login, cek error.log.'; Write-Log "login: $_" } })
$pu.Prev.add_Click({ if ($script:session) { $null = $script:session.TrySkipPreviousAsync() }; Poke-Media })
$pu.Play.add_Click({ if ($script:session) { $null = $script:session.TryTogglePlayPauseAsync() }; Poke-Media })
$pu.Skip.add_Click({ if ($script:session) { $null = $script:session.TrySkipNextAsync() }; Poke-Media })
$item = $menu.Items.Add('Panel pemutar + antrean')
$item.add_Click({ Switch-Panel })
