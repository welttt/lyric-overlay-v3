# Live animation preview inside the settings window: a mirror of the real overlay, so what you see is what you get.

$script:pvHoverAnim = $null
$script:pvHoverFont = $null
$script:pvBrush = $null

function Test-PreviewReady {
    $script:settingsWin -and $cfg.pvShow -and $script:settingsWin.WindowState -ne 'Minimized' -and -not $script:editing -and $script:hkCapture -eq 0
}

# play one animation without selecting it
function Show-PreviewAnim([string]$name) {
    if ($name) { $script:forceAnim = $name }
    try { Show-Preview } finally { $script:forceAnim = $null }
}

# the lyric sits in the middle of its area: show a middle band so the text stays readable, everything for big scenes
function Update-PreviewMirror {
    if ($null -eq $script:pvBrush -or $null -eq $script:settingsWin -or $script:settingsWin.WindowState -eq 'Minimized') { return }
    $W = [double]$rootGrid.ActualWidth; $H = [double]$rootGrid.ActualHeight
    $pw = [double]$script:ui.PreviewMirror.ActualWidth; $ph = [double]$script:ui.PreviewMirror.ActualHeight
    if ($W -gt 1 -and $H -gt 1 -and $pw -gt 1) {
        $band = if ($script:isCollage) { $H } else { [Math]::Min($H, [Math]::Max($H * 0.65, $W * $ph / $pw)) }
        $rect = New-Object System.Windows.Rect(0, (($H - $band) / 2), $W, $band)
        if ($script:pvBrush.Viewbox -ne $rect) { $script:pvBrush.Viewbox = $rect }
    }
    $script:ui.PreviewNote.Text = if (-not $window.IsVisible) { 'Lirik sedang disembunyikan. Nyalakan tampilan lirik untuk melihat pratinjau.' } else { '' }
}

function Apply-PreviewPane {
    if ($null -eq $script:settingsWin) { return }
    $on = [bool]$cfg.pvShow
    $script:ui.PreviewPane.Visibility = if ($on) { 'Visible' } else { 'Collapsed' }
    $script:ui.PreviewMirror.Fill = if ($on) { $script:pvBrush } else { $null }
}

$script:pvLoopTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:pvLoopTimer.Interval = [TimeSpan]::FromMilliseconds(3200)
$script:pvLoopTimer.Add_Tick({
    # never replace the real lyric while music is playing
    try { if ($cfg.pvLoop -and -not $script:playing -and (Test-PreviewReady)) { Show-PreviewAnim $script:pvHoverAnim } }
    catch { Write-Log "preview loop: $_" }
})

$script:pvViewTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:pvViewTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:pvViewTimer.Add_Tick({ try { Update-PreviewMirror } catch { Write-Log "preview: $_"; $script:pvViewTimer.Stop() } })

# short delay, so moving the mouse across the list does not start every animation on the way
$script:pvHoverTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:pvHoverTimer.Interval = [TimeSpan]::FromMilliseconds(220)
$script:pvHoverTimer.Add_Tick({
    $script:pvHoverTimer.Stop()
    try {
        if (-not (Test-PreviewReady)) { return }
        if ($script:pvHoverFont -and $fontMap.Contains($script:pvHoverFont)) {
            $main.FontFamily = $fontMap[$script:pvHoverFont]; $next.FontFamily = $main.FontFamily
        }
        Show-PreviewAnim $script:pvHoverAnim
        $script:pvLoopTimer.Stop(); $script:pvLoopTimer.Start()
    } catch { Write-Log "preview hover: $_" }
})

function Get-HoverItem($source) {
    $node = $source
    while ($node -and $node -isnot [System.Windows.Controls.ListBoxItem]) {
        if ($node -isnot [System.Windows.Media.Visual]) { return $null }
        $node = [System.Windows.Media.VisualTreeHelper]::GetParent($node)
    }
    $node
}

function Initialize-Preview($w) {
    $script:pvBrush = New-Object System.Windows.Media.VisualBrush($rootGrid)
    $script:pvBrush.Stretch = 'Uniform'
    $script:pvBrush.ViewboxUnits = 'Absolute'

    $script:ui.Anim.add_MouseMove({
        param($sender, $e)
        if (-not $cfg.pvHover) { return }
        $item = Get-HoverItem $e.OriginalSource
        if ($null -eq $item -or [string]$item.Content -eq $script:pvHoverAnim) { return }
        $script:pvHoverAnim = [string]$item.Content
        $script:pvHoverTimer.Stop(); $script:pvHoverTimer.Start()
    })
    $script:ui.Anim.add_MouseLeave({
        if (-not $script:pvHoverAnim) { return }
        $script:pvHoverAnim = $null
        $script:pvHoverTimer.Stop()
        if (Test-PreviewReady) { Show-Preview }
    })
    $script:ui.Font.add_MouseMove({
        param($sender, $e)
        if (-not $cfg.pvHover) { return }
        $item = Get-HoverItem $e.OriginalSource
        if ($null -eq $item -or [string]$item.Tag -eq $script:pvHoverFont) { return }
        $script:pvHoverFont = [string]$item.Tag
        $script:pvHoverTimer.Stop(); $script:pvHoverTimer.Start()
    })
    $script:ui.Font.add_MouseLeave({
        if (-not $script:pvHoverFont) { return }
        $script:pvHoverFont = $null
        $script:pvHoverTimer.Stop()
        Apply-Style
        if (Test-PreviewReady) { Show-Preview }
    })
    $script:ui.PvShow.add_Click({ Apply-PreviewPane; if ($cfg.pvShow) { Show-Preview } })

    Apply-PreviewPane
    $script:pvViewTimer.Start()
    $script:pvLoopTimer.Start()
    $w.add_Closed({
        $script:pvViewTimer.Stop(); $script:pvLoopTimer.Stop(); $script:pvHoverTimer.Stop()
        $script:pvHoverAnim = $null
        if ($script:pvHoverFont) { $script:pvHoverFont = $null; Apply-Style }
        $script:pvBrush = $null
    })
}
