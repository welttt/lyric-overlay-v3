# Custom global shortcuts. Loaded by LyricOverlay.ps1 before the settings window opens.
# settings.json keeps only the changed ones: "hotkeys": { "11": "3:79" }  (action id : modifiers:virtual key, "" = none)
# modifiers: 1 = Alt, 2 = Ctrl, 4 = Shift, 8 = Win

$script:hkDefs = @(
    @(11, 'Buka pengaturan', '3:79'), @(10, 'Atur / kunci posisi', '3:69'), @(1, 'Tampil / sembunyikan semua', '3:72'),
    @(12, 'Kartu musik on/off', '3:75'), @(27, 'Ganti animasi kartu', ''), @(2, 'Ganti gaya', '3:83'), @(3, 'Preset posisi lirik', '3:80'),
    @(4, 'Lirik diperlambat', '3:188'), @(5, 'Lirik dipercepat', '3:190'), @(6, 'Huruf lebih kecil', '3:189'),
    @(7, 'Huruf lebih besar', '3:187'), @(8, 'Latar gelap on/off', '3:66'), @(13, 'Semua animasi latar on/off', '3:65'),
    @(14, 'Animasi lirik berikutnya', '3:78'), @(23, 'Animasi lirik sebelumnya', ''), @(24, 'Animasi acak on/off', ''),
    @(25, 'Coba animasi', ''), @(15, 'Ganti tipe 3D', '3:68'), @(16, 'Ganti pola perpindahan', '3:71'),
    @(17, 'Ganti highlight', '3:74'), @(18, 'Ganti huruf meloncat', '3:76'), @(26, 'Font berikutnya', ''),
    @(19, 'Gambar lirik on/off', '3:73'), @(20, 'Ganti animasi gambar', '3:85'), @(21, 'Warna ikut lagu on/off', '3:67'),
    @(22, 'Panel pemutar', '3:77'), @(101, 'Simpan lirik (Lyric Memory)', '3:70'),
    @(201, 'PNGTuber: tampil / sembunyi', '3:84'), @(202, 'PNGTuber: karakter berikutnya', '3:221'),
    @(203, 'PNGTuber: karakter sebelumnya', '3:219'), @(204, 'PNGTuber: atur posisi', '3:89'),
    @(9, 'Keluar aplikasi', '3:81')
)
$script:hkCapture = 0      # id of the action that is waiting for a key, 0 = none
$script:hkFailed = @{}

# settings.json gives back an object, the running app uses a hashtable
$map = @{}
if ($cfg.hotkeys -is [System.Collections.IDictionary]) { $map = $cfg.hotkeys }
elseif ($cfg.hotkeys) { foreach ($p in $cfg.hotkeys.PSObject.Properties) { $map[$p.Name] = [string]$p.Value } }
$cfg.hotkeys = $map

function Get-HotkeyValue([int]$id) {
    if ($cfg.hotkeys.ContainsKey("$id")) { return [string]$cfg.hotkeys["$id"] }
    foreach ($d in $script:hkDefs) { if ($d[0] -eq $id) { return [string]$d[2] } }
    ''
}

function Format-Hotkey([string]$value) {
    if ($value -notmatch '^(\d+):(\d+)$') { return 'Tidak ada' }
    $mods = [int]$Matches[1]; $vk = [int]$Matches[2]
    $parts = @()
    if ($mods -band 2) { $parts += 'Ctrl' }
    if ($mods -band 1) { $parts += 'Alt' }
    if ($mods -band 4) { $parts += 'Shift' }
    if ($mods -band 8) { $parts += 'Win' }
    $special = @{ 186 = ';'; 187 = '='; 188 = ','; 189 = '-'; 190 = '.'; 191 = '/'; 192 = '`'; 219 = '['; 220 = '\'; 221 = ']'; 222 = "'" }
    $name = if ($special.ContainsKey($vk)) { $special[$vk] }
            elseif (($vk -ge 48 -and $vk -le 57) -or ($vk -ge 65 -and $vk -le 90)) { [string][char]$vk }
            else { [string][System.Windows.Input.KeyInterop]::KeyFromVirtualKey($vk) }
    ($parts + $name) -join '+'
}

function Unregister-Hotkeys {
    foreach ($d in $script:hkDefs) { [void][Native]::UnregisterHotKey($handle, [int]$d[0]) }
}

function Register-Hotkeys {
    Unregister-Hotkeys
    $script:hkFailed = @{}
    foreach ($d in $script:hkDefs) {
        $id = [int]$d[0]
        if ((Get-HotkeyValue $id) -notmatch '^(\d+):(\d+)$') { continue }
        if (-not [Native]::RegisterHotKey($handle, $id, [uint32]$Matches[1], [uint32]$Matches[2])) {
            $script:hkFailed[$id] = $true
            Write-Log "hotkey $($d[1]) dipakai aplikasi lain"
        }
    }
}

function Update-HotkeyList {
    if ($null -eq $script:settingsWin -or $null -eq $script:ui.HotkeyList) { return }
    foreach ($row in $script:ui.HotkeyList.Children) {
        $button = $row.Children[0]
        $id = [int]$button.Tag
        $button.Content = if ($script:hkCapture -eq $id) { 'Tekan tombol...' } else { Format-Hotkey (Get-HotkeyValue $id) }
        $row.Children[1].Opacity = if ($script:hkFailed.ContainsKey($id)) { 1 } else { 0 }
    }
    $script:ui.HotkeyHint.Text = "$(Format-Hotkey (Get-HotkeyValue 11)) buka pengaturan   |   $(Format-Hotkey (Get-HotkeyValue 10)) atur posisi lirik"
}

function Stop-HotkeyCapture([string]$message = '') {
    if ($script:hkCapture -eq 0) { return }
    $script:hkCapture = 0
    Register-Hotkeys
    if ($script:settingsWin -and $script:ui.HotkeyStatus) { $script:ui.HotkeyStatus.Text = $message }
    Update-HotkeyList
}

# global hotkeys are off while waiting, so an already used combination reaches the settings window
function Start-HotkeyCapture([int]$id) {
    $script:hkCapture = $id
    Unregister-Hotkeys
    $script:ui.HotkeyStatus.Text = 'Tekan kombinasi baru.  Esc = batal,  Delete = kosongkan.'
    Update-HotkeyList
}

function Read-HotkeyPress($e) {
    if ($script:hkCapture -eq 0) { return }
    $e.Handled = $true
    $key = $e.Key
    if ($key -eq [System.Windows.Input.Key]::System) { $key = $e.SystemKey }
    if ($key -eq [System.Windows.Input.Key]::ImeProcessed) { $key = $e.ImeProcessedKey }
    if ([string]$key -in 'LeftCtrl', 'RightCtrl', 'LeftAlt', 'RightAlt', 'LeftShift', 'RightShift', 'LWin', 'RWin') { return }
    $mods = [int][System.Windows.Input.Keyboard]::Modifiers   # Alt 1, Ctrl 2, Shift 4, Win 8
    $id = $script:hkCapture
    if ($mods -eq 0 -and [string]$key -eq 'Escape') { Stop-HotkeyCapture 'Dibatalkan.'; return }
    if ($mods -eq 0 -and [string]$key -in 'Delete', 'Back') {
        $cfg.hotkeys["$id"] = ''; Save-Config; Stop-HotkeyCapture 'Shortcut dikosongkan.'; return
    }
    $isF = [string]$key -match '^F\d+$'
    if (-not $isF -and -not ($mods -band 11)) {
        $script:ui.HotkeyStatus.Text = 'Pakai Ctrl, Alt, atau Win bersama tombolnya (tombol F1-F24 boleh sendiri).'
        return
    }
    $vk = [System.Windows.Input.KeyInterop]::VirtualKeyFromKey($key)
    if ($vk -le 0) { return }
    $value = "${mods}:$vk"
    $old = Get-HotkeyValue $id
    # test with Windows first: another program may own the combination
    if (-not [Native]::RegisterHotKey($handle, 900, [uint32]$mods, [uint32]$vk)) {
        $script:ui.HotkeyStatus.Text = "$(Format-Hotkey $value) sudah dipakai aplikasi lain atau Windows. Coba yang lain."
        return
    }
    [void][Native]::UnregisterHotKey($handle, 900)
    $message = "Tersimpan: $(Format-Hotkey $value)"
    foreach ($d in $script:hkDefs) {
        if ($d[0] -ne $id -and (Get-HotkeyValue $d[0]) -eq $value) {
            $cfg.hotkeys["$($d[0])"] = $old
            $message += ". '$($d[1])' sekarang memakai $(Format-Hotkey $old)."
        }
    }
    $cfg.hotkeys["$id"] = $value
    Save-Config
    Stop-HotkeyCapture $message
}

function Initialize-HotkeyPage($w) {
    foreach ($d in $script:hkDefs) {
        $row = New-Object System.Windows.Controls.DockPanel
        $row.Margin = '0,3,0,3'
        $button = New-Object System.Windows.Controls.Button
        $button.Tag = [int]$d[0]
        $button.MinWidth = 170
        [System.Windows.Controls.DockPanel]::SetDock($button, 'Right')
        $button.add_Click({ param($sender, $e) Stop-HotkeyCapture; Start-HotkeyCapture ([int]$sender.Tag) })
        $warn = New-Object System.Windows.Controls.TextBlock
        $warn.Text = 'bentrok'
        $warn.Foreground = [System.Windows.Media.Brushes]::OrangeRed
        $warn.VerticalAlignment = 'Center'
        $warn.Margin = '0,0,10,0'
        [System.Windows.Controls.DockPanel]::SetDock($warn, 'Right')
        $name = New-Object System.Windows.Controls.TextBlock
        $name.Text = $d[1]
        $name.VerticalAlignment = 'Center'
        foreach ($c in $button, $warn, $name) { [void]$row.Children.Add($c) }
        [void]$script:ui.HotkeyList.Children.Add($row)
    }
    $script:ui.HotkeyReset.add_Click({
        Stop-HotkeyCapture
        $cfg.hotkeys = @{}
        Save-Config; Register-Hotkeys
        $script:ui.HotkeyStatus.Text = 'Semua shortcut kembali ke bawaan.'
        Update-HotkeyList
    })
    $w.add_PreviewKeyDown({ param($sender, $e) try { Read-HotkeyPress $e } catch { Write-Log "shortcut: $_"; Stop-HotkeyCapture } })
    $w.add_Deactivated({ Stop-HotkeyCapture })
    $w.add_Closed({ Stop-HotkeyCapture })
    Update-HotkeyList
}
