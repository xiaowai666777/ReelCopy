# Rebuild the native launcher resources using the same geometry as the desktop wordmark.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore,PresentationFramework,WindowsBase
$root = (Resolve-Path "$PSScriptRoot\..").Path
function New-LauncherIcon([int]$Size, [bool]$Square) {
    $visual = [Windows.Media.DrawingVisual]::new()
    $dc = $visual.RenderOpen()
    $dc.PushTransform([Windows.Media.ScaleTransform]::new($Size / 128, $Size / 128))
    $radius = if ($Square) { 0 } else { 28 }
    $dc.DrawRoundedRectangle([Windows.Media.SolidColorBrush]::new([Windows.Media.ColorConverter]::ConvertFromString('#171B23')), $null,
        [Windows.Rect]::new(0,0,128,128), $radius, $radius)
    $orange = [Windows.Media.LinearGradientBrush]::new([Windows.Media.ColorConverter]::ConvertFromString('#FFD077'),
        [Windows.Media.ColorConverter]::ConvertFromString('#FF7A33'), 70)
    $dc.DrawGeometry($orange, $null, [Windows.Media.Geometry]::Parse('M 27,33 Q 27,24 36,24 L 69,24 89,44 89,58 68,58 68,51 47,51 47,95 76,95 76,104 36,104 Q 27,104 27,95 Z'))
    $dc.DrawGeometry([Windows.Media.Brushes]::White, $null, [Windows.Media.Geometry]::Parse('M 57,67 L 86,67 86,55 107,75 86,95 86,83 57,83 Z'))
    $dc.Pop()
    $dc.Close()
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($Size,$Size,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($visual)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    if ($Square) {
        $opaque = [Windows.Media.Imaging.FormatConvertedBitmap]::new($bitmap, [Windows.Media.PixelFormats]::Bgr24, $null, 0)
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($opaque))
    } else {
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    }
    $buffer = [IO.MemoryStream]::new()
    $encoder.Save($buffer)
    return ,$buffer.ToArray()
}
$icons = @(16,24,32,48,64,128,256)
$stream = [IO.MemoryStream]::new()
$writer = [IO.BinaryWriter]::new($stream)
$writer.Write([uint16]0)
$writer.Write([uint16]1)
$writer.Write([uint16]$icons.Length)
$offset = 6 + 16 * $icons.Length
$frames = [Collections.ArrayList]::new()
foreach ($size in $icons) {
    [byte[]]$bytes = New-LauncherIcon $size $false
    [void]$frames.Add($bytes)
    $writer.Write([byte]($size % 256))
    $writer.Write([byte]($size % 256))
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]32)
    $writer.Write([uint32]$bytes.Length)
    $writer.Write([uint32]$offset)
    $offset += $bytes.Length
}
foreach ($frame in $frames) { $writer.Write([byte[]]$frame) }
$writer.Flush()
[IO.File]::WriteAllBytes("$root\Windows\ReelCopy.Desktop\ReelCopy.ico",$stream.ToArray())
$android = "$root\Mobile\Android\app\src\main\res\drawable-nodpi"
$ios = "$root\Mobile\iOS\Assets.xcassets\AppIcon.appiconset"
New-Item -ItemType Directory -Path $android,$ios -Force | Out-Null
[IO.File]::WriteAllBytes("$android\reelcopy.png",(New-LauncherIcon 192 $false))
[IO.File]::WriteAllBytes("$ios\Icon.png",(New-LauncherIcon 1024 $true))
