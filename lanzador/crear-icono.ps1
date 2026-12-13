# Crea AppIcon.icns, el icono de la app para macOS, con el mismo logotipo que la versión de Windows y que
# frontend/public/favicon.svg (cuadrado azul redondeado con una línea de tendencia blanca), en el formato de los
# iconos de macOS: el cuadrado ocupa 824 de 1024 píxeles, centrado, con las esquinas redondeadas.
# Solo hace falta si cambia el diseño.
#
# Uso: powershell -NoProfile -ExecutionPolicy Bypass -File crear-icono.ps1

Add-Type -AssemblyName System.Drawing

$out = Join-Path $PSScriptRoot "AppIcon.icns"
$blue = [Drawing.Color]::FromArgb(255, 0x25, 0x7d, 0xe0)

function New-Logo([int]$s) {
  $bmp = New-Object Drawing.Bitmap $s, $s, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.Clear([Drawing.Color]::Transparent)
  $u = $s / 1024.0
  $x0 = 100 * $u; $side = 824 * $u; $d = 2 * 185 * $u

  # Sombra suave bajo el cuadrado (como los iconos de macOS)
  if ($s -ge 64) {
    for ($i = 6; $i -ge 1; $i--) {
      $grow = $i * 2.2 * $u
      $sp = New-Object Drawing.Drawing2D.GraphicsPath
      $sx = $x0 - $grow; $sy = $x0 - $grow + 10 * $u; $ss = $side + 2 * $grow; $sd = $d + 2 * $grow
      $sp.AddArc($sx, $sy, $sd, $sd, 180, 90)
      $sp.AddArc($sx + $ss - $sd, $sy, $sd, $sd, 270, 90)
      $sp.AddArc($sx + $ss - $sd, $sy + $ss - $sd, $sd, $sd, 0, 90)
      $sp.AddArc($sx, $sy + $ss - $sd, $sd, $sd, 90, 90)
      $sp.CloseFigure()
      $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(10, 0, 0, 0))), $sp)
    }
  }

  $path = New-Object Drawing.Drawing2D.GraphicsPath
  $path.AddArc($x0, $x0, $d, $d, 180, 90)
  $path.AddArc($x0 + $side - $d, $x0, $d, $d, 270, 90)
  $path.AddArc($x0 + $side - $d, $x0 + $side - $d, $d, $d, 0, 90)
  $path.AddArc($x0, $x0 + $side - $d, $d, $d, 90, 90)
  $path.CloseFigure()
  $g.FillPath((New-Object Drawing.SolidBrush $blue), $path)

  # Línea de tendencia: el dibujo original mide 32 x 32 y ocupa todo el cuadrado
  $k = $side / 32.0
  $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([Math]::Max(1.4, 2.6 * $k))
  $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
  $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
  $pen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
  $pts = [Drawing.PointF[]]@(
    (New-Object Drawing.PointF ($x0 + 8 * $k), ($x0 + 21.5 * $k)),
    (New-Object Drawing.PointF ($x0 + 13 * $k), ($x0 + 15.5 * $k)),
    (New-Object Drawing.PointF ($x0 + 17 * $k), ($x0 + 19 * $k)),
    (New-Object Drawing.PointF ($x0 + 24 * $k), ($x0 + 10.5 * $k))
  )
  $g.DrawLines($pen, $pts)
  $r = [Math]::Max(1.1, 2.2 * $k)
  $cx = $x0 + 24 * $k; $cy = $x0 + 10.5 * $k
  $g.FillEllipse([Drawing.Brushes]::White, [single]($cx - $r), [single]($cy - $r), [single](2 * $r), [single](2 * $r))
  $g.Dispose()
  $ms = New-Object IO.MemoryStream
  $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  return , $ms.ToArray()
}

function Write-BE32([IO.BinaryWriter]$w, [UInt32]$v) {
  $b = [BitConverter]::GetBytes($v); [Array]::Reverse($b); $w.Write($b)
}

# Tipos de imagen PNG de un .icns y su tamaño en píxeles (16, 32, 128, 256 y 512 puntos, en 1x y 2x).
$entries = @(
  @("icp4", 16), @("ic11", 32), @("icp5", 32), @("ic12", 64), @("icp6", 64),
  @("ic07", 128), @("ic13", 256), @("ic08", 256), @("ic14", 512), @("ic09", 512), @("ic10", 1024)
)
$cache = @{}
$body = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $body
foreach ($e in $entries) {
  $size = $e[1]
  if (-not $cache.ContainsKey($size)) { $cache[$size] = New-Logo $size }
  $png = $cache[$size]
  $bw.Write([Text.Encoding]::ASCII.GetBytes($e[0]))
  Write-BE32 $bw ([UInt32]($png.Length + 8))
  $bw.Write($png)
}
$bw.Flush()
$file = New-Object IO.MemoryStream
$fw = New-Object IO.BinaryWriter $file
$fw.Write([Text.Encoding]::ASCII.GetBytes("icns"))
Write-BE32 $fw ([UInt32]($body.Length + 8))
$fw.Write($body.ToArray())
$fw.Flush()
[IO.File]::WriteAllBytes($out, $file.ToArray())
[IO.File]::WriteAllBytes((Join-Path $PSScriptRoot "AppIcon-1024.png"), $cache[1024])
"Creado $out ($($file.Length) bytes)"
