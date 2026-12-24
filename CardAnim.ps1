# Small pixel-art scenes in a strip at the bottom of the music card. All characters are drawn here.
# The hero plays by itself while music is playing and rests while it is paused.

# '#' = main colour, 'o' = second colour, '.' = empty; one square = 2 units
function New-PixelShape([string[]]$rows, [string]$mark, [double]$px = 2) {
    $group = New-Object System.Windows.Media.GeometryGroup
    $group.FillRule = 'Nonzero'
    for ($y = 0; $y -lt $rows.Count; $y++) {
        for ($x = 0; $x -lt $rows[$y].Length; $x++) {
            if ([string]$rows[$y][$x] -ne $mark) { continue }
            $group.Children.Add((New-Object System.Windows.Media.RectangleGeometry((New-Object System.Windows.Rect(($x * $px), ($y * $px), $px, $px)))))
        }
    }
    $group.Freeze()
    $group
}

function New-Sprite($frames, [string]$main, [string]$second) {
    $canvas = New-Object System.Windows.Controls.Canvas
    $a = New-Object System.Windows.Shapes.Path; $a.Fill = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $main)
    $b = New-Object System.Windows.Shapes.Path; $b.Fill = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $second)
    [void]$canvas.Children.Add($a); [void]$canvas.Children.Add($b)
    $shapes = @(foreach ($f in $frames) { , @((New-PixelShape $f '#'), (New-PixelShape $f 'o')) })
    $sprite = @{ el = $canvas; a = $a; b = $b; shapes = $shapes; frame = -1 }
    Set-SpriteFrame $sprite 0
    $sprite
}
function Set-SpriteFrame($sprite, [int]$n) {
    $n = $n % $sprite.shapes.Count
    if ($sprite.frame -eq $n) { return }
    $sprite.frame = $n
    $sprite.a.Data = $sprite.shapes[$n][0]; $sprite.b.Data = $sprite.shapes[$n][1]
}
function Move-Sprite($sprite, [double]$x, [double]$y) {
    [System.Windows.Controls.Canvas]::SetLeft($sprite.el, $x)
    [System.Windows.Controls.Canvas]::SetTop($sprite.el, $y)
}

$script:caArt = @{
    cat1 = @('........#.#', '........###', '#.......#o#', '#.......###', '.########..', '.########..', '.#.#..#.#..')
    cat2 = @('........#.#', '........###', '........#o#', '##......###', '.########..', '.########..', '..#.#..#.#.')
    astro1 = @('..####..', '.#oooo#.', '.#oooo#.', '..####..', 'o######.', 'o.####.#', '..#..#..', '.##..##.')
    astro2 = @('..####..', '.#oooo#.', '.#oooo#.', '..####..', 'o######.', 'o.####.#', '...##...', '..####..')
    fish1 = @('#...####..', '##.######.', '#######o##', '##.######.', '#...####..')
    fish2 = @('....####..', '##.######.', '#######o##', '##.######.', '....####..')
    rocket1 = @('..#####...', 'o.##oo###.', '.o#########', 'o.##oo###.', '..#####...')
    rocket2 = @('..#####...', '.o##oo###.', 'o.#########', '.o##oo###.', '..#####...')
    crate = @('######', '#oooo#', '#o##o#', '#o##o#', '#oooo#', '######')
    star = @('...#...', '..###..', '###o###', '.#####.', '.##.##.')
    rock = @('..###.', '.##o##', '######', '##o###', '.####.')
    jelly = @('.####.', '##o###', '######', '#.#.#.', '.#.#.#')
}

$script:caScene = $null

# ---------- the strip ----------
$script:caCanvas = New-Object System.Windows.Controls.Canvas
$script:caCanvas.Width = 320; $script:caCanvas.Height = 48; $script:caCanvas.ClipToBounds = $true
$box = New-Object System.Windows.Controls.Viewbox
$box.Child = $script:caCanvas
$script:caStrip = New-Object System.Windows.Controls.Border
$script:caStrip.Height = 48; $script:caStrip.Margin = '0,6,0,0'
$script:caStrip.CornerRadius = New-Object System.Windows.CornerRadius(8)
$script:caStrip.Background = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color '#88000000')
$script:caStrip.ClipToBounds = $true
$script:caStrip.Child = $box
$script:caStrip.Visibility = 'Collapsed'

$grid = $cardUi.CardGrid
$cardUi.Card.Child = $null
$dock = New-Object System.Windows.Controls.DockPanel
[System.Windows.Controls.DockPanel]::SetDock($script:caStrip, 'Bottom')
[void]$dock.Children.Add($script:caStrip)
[void]$dock.Children.Add($grid)
$cardUi.Card.Child = $dock

function New-CardScene([int]$kind) {
    $canvas = $script:caCanvas
    $canvas.Children.Clear()
    $art = $script:caArt
    $s = @{ kind = $kind; t = 0.0; h = 0.0; v = 0.0; y = 14.0; ox = 330.0; lane = 0; score = 0; got = $false; dots = @() }
    $colors = @{ 1 = '#FFFFE9A8'; 2 = '#FFFFFFFF'; 3 = '#FF6CD9FF'; 4 = '#FF9AA4C8' }
    $rand2 = New-Object System.Random(7)
    foreach ($i in 0..11) {   # background: stars or bubbles
        $dot = New-Object System.Windows.Shapes.Ellipse
        $size = if ($kind -eq 3) { 3 + $rand2.Next(3) } else { 2 }
        $dot.Width = $size; $dot.Height = $size; $dot.Opacity = 0.45
        $dot.Fill = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $colors[$kind])
        [void]$canvas.Children.Add($dot)
        $s.dots += @{ el = $dot; x = [double]$rand2.Next(320); y = [double]$rand2.Next(36); speed = 0.3 + $rand2.NextDouble() }
    }
    if ($kind -le 2) {
        $ground = New-Object System.Windows.Shapes.Rectangle
        $ground.Width = 320; $ground.Height = 6
        $ground.Fill = New-Object System.Windows.Media.SolidColorBrush(ConvertTo-Color $(if ($kind -eq 1) { '#FF6B5B95' } else { '#FF9A9AA8' }))
        [System.Windows.Controls.Canvas]::SetTop($ground, 42)
        [void]$canvas.Children.Add($ground)
    }
    switch ($kind) {
        1 { $s.hero = New-Sprite @($art.cat1, $art.cat2) '#FFFFB067' '#FF202020'; $s.item = New-Sprite @(, $art.crate) '#FFC98B4B' '#FF7A4B25'; $s.itemY = 30 }
        2 { $s.hero = New-Sprite @($art.astro1, $art.astro2) '#FFF2F4FF' '#FF4CC9F0'; $s.item = New-Sprite @(, $art.star) '#FFFFD93D' '#FFFFF4B0'; $s.itemY = 2 }
        3 { $s.hero = New-Sprite @($art.fish1, $art.fish2) '#FFFF7B54' '#FF101010'; $s.item = New-Sprite @(, $art.jelly) '#FFD77BFF' '#FFFFFFFF'; $s.itemY = 4 }
        4 { $s.hero = New-Sprite @($art.rocket1, $art.rocket2) '#FFE8ECF4' '#FFFF6B35'; $s.item = New-Sprite @(, $art.rock) '#FF8D7B6A' '#FF5C5048'; $s.itemY = 4 }
    }
    $text = New-Object System.Windows.Controls.TextBlock
    $text.FontSize = 10; $text.Foreground = [System.Windows.Media.Brushes]::White; $text.Opacity = 0.8
    $text.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas')
    [System.Windows.Controls.Canvas]::SetLeft($text, 272); [System.Windows.Controls.Canvas]::SetTop($text, 2)
    $s.text = $text
    foreach ($el in $s.item.el, $s.hero.el, $text) { [void]$canvas.Children.Add($el) }
    $script:caScene = $s
    Step-CardScene 0
}

# dt = 1 is one tick of normal speed
function Step-CardScene([double]$dt) {
    $s = $script:caScene
    $s.t += $dt
    $kind = $s.kind
    $heroX = 40.0
    foreach ($d in $s.dots) {
        if ($kind -eq 3) { $d.y -= $d.speed * $dt * 0.6; if ($d.y -lt -6) { $d.y = 48 } }
        $d.x -= $d.speed * $dt * $(if ($kind -eq 4) { 3 } else { 0.6 })
        if ($d.x -lt -6) { $d.x += 326 }
        [System.Windows.Controls.Canvas]::SetLeft($d.el, $d.x); [System.Windows.Controls.Canvas]::SetTop($d.el, $d.y)
    }
    $s.ox -= 4 * $dt
    if ($s.ox -lt -20) {
        $s.ox = 330 + $rand.Next(60); $s.got = $false
        $s.lane = $rand.Next(2)
        if ($kind -ge 3) { $s.itemY = if ($s.lane -eq 0) { 4 } else { 32 } }
        if ($kind -ne 2) { $s.score++ }
    }
    if ($kind -le 2) {
        # jump just in time: over the crate, or up to the star
        $near = if ($kind -eq 1) { 28 } else { 34 }
        if ($s.h -le 0 -and $s.ox - $heroX -le $near -and $s.ox -gt $heroX) { $s.v = 7.5 }
        if ($s.h -gt 0 -or $s.v -gt 0) {
            $s.h += $s.v * $dt - 0.5 * $dt * $dt
            $s.v -= $dt
            if ($s.h -le 0) { $s.h = 0; $s.v = 0 }
        }
        $tall = if ($kind -eq 1) { 14 } else { 16 }
        $heroY = 42 - $tall - $s.h
        if ($kind -eq 2 -and -not $s.got -and [Math]::Abs($s.ox - $heroX) -lt 12 -and $s.h -gt 14) { $s.got = $true; $s.score++ }
        Set-SpriteFrame $s.hero $(if ($s.h -gt 0) { 0 } else { [int][Math]::Floor($s.t / 3) })
    } else {
        # swim / fly to the lane the obstacle is not in
        $target = if ($s.ox -lt 170 -and $s.ox -gt 20) { if ($s.lane -eq 0) { 30 } else { 6 } } else { 18 + 4 * [Math]::Sin($s.t / 6) }
        $s.y += ($target - $s.y) * [Math]::Min(1, 0.22 * $dt)
        $heroY = $s.y
        Set-SpriteFrame $s.hero ([int][Math]::Floor($s.t / 3))
    }
    Move-Sprite $s.hero $heroX $heroY
    $s.item.el.Visibility = if ($s.got) { 'Hidden' } else { 'Visible' }
    Move-Sprite $s.item $s.ox $s.itemY
    $s.text.Text = '{0:D4}' -f $s.score
}

function Get-CardSceneKind {
    $pick = [int]$cfg.cardAnim
    if ($pick -le 4) { return $pick }
    # "ganti tiap lagu": the same song always gets the same scene
    $sum = 0; foreach ($ch in ([string]$script:songKey).ToCharArray()) { $sum += [int]$ch }
    1 + $sum % 4
}

$script:caTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:caTimer.Interval = [TimeSpan]::FromMilliseconds(66)
$script:caTimer.Add_Tick({
    try {
        $kind = Get-CardSceneKind
        if ($kind -eq 0 -or -not $card.IsVisible) { $script:caTimer.Interval = [TimeSpan]::FromMilliseconds(500); return }
        if ($null -eq $script:caScene -or $script:caScene.kind -ne $kind) { New-CardScene $kind }
        # paused: stand still, except while the settings or edit mode are open so the choice can be seen
        if (-not ($script:playing -or $script:settingsWin -or $script:editing)) { $script:caTimer.Interval = [TimeSpan]::FromMilliseconds(500); return }
        if ($script:caTimer.Interval.TotalMilliseconds -ne 66) { $script:caTimer.Interval = [TimeSpan]::FromMilliseconds(66) }
        Step-CardScene (1.32 * [double]$cfg.cardAnimSpeed / 100)
    } catch { Write-Log "animasi kartu: $_ $($_.ScriptStackTrace)"; $script:caTimer.Stop() }
})

# the card gets taller by the height of the strip (see Apply-CardLayout)
$script:cardLayKey = ''
Apply-CardLayout
$script:caTimer.Start()
