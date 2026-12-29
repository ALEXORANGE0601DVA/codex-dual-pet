# Draw in the existing character transform. The badge and speech are separate.
# All accents share the pet's 120 ms clock and use the current cutout's height.
function Draw-FishAccent {
  param([Drawing.Graphics]$G, [string]$Effect, [int]$Frame, [int[]]$Bounds)
  if (-not $Effect -or $Frame -lt 0 -or $Frame -ge 30) { return }
  $baseY = [Math]::Clamp(84.0 + $Bounds[1] + 0.52*$Bounds[3], 308.0, 394.0)
  $fade = [Math]::Min(1.0, (30-$Frame)/5.0)
  $fill = [Drawing.SolidBrush]::new([Drawing.Color]::Empty)
  $edge = [Drawing.Pen]::new([Drawing.Color]::Empty, 2.0)
  $shine = [Drawing.Pen]::new([Drawing.Color]::Empty, 2.0)
  $path = [Drawing.Drawing2D.GraphicsPath]::new()
  try {
    $edge.LineJoin = $shine.LineJoin = 'Round'
    $edge.StartCap = $edge.EndCap = $shine.StartCap = $shine.EndCap = 'Round'
    # Two staggered streams stay at the sides, even on short reclining looks.
    for ($i=0; $i -lt 6; $i++) {
      $side = if ($i % 2) { 1 } else { -1 }
      $t = (($Frame + $i*4 + 2) % 24) / 24.0
      $wave = [Math]::Sin($t * [Math]::PI)
      $alpha = [int](255 * $fade * [Math]::Min(1.0, $wave*2.5))
      if ($alpha -lt 1 -and -not ($Effect -eq 'sleep' -and $i -eq 0)) { continue }
      $phase = 2*[Math]::PI*$t + $i
      $x = 170.0 + $side * (128 + 12*[Math]::Sin($phase))
      $y = $baseY - 108*$t
      $r = (8 + ($i % 3)*4) * (0.55 + 0.45*$wave)
      $edge.Color = [Drawing.Color]::FromArgb($alpha, 255,255,255)
      $edge.Width = 2
      $path.Reset()
      switch ($Effect) {
        'bubbles' {
          $fill.Color = [Drawing.Color]::FromArgb([int](0.48*$alpha), 96,216,255)
          $shine.Color = [Drawing.Color]::FromArgb($alpha, 43,158,236)
          $path.AddEllipse(($x-$r),($y-$r),2*$r,2*$r)
          $G.FillPath($fill,$path)
          $G.DrawPath($edge,$path)
          $G.DrawArc($shine, [float]($x-$r+1),[float]($y-$r+1),[float](2*$r-2),[float](2*$r-2),12,128)
          $G.DrawArc($edge, [float]($x-0.62*$r),[float]($y-0.62*$r),[float](1.24*$r),[float](1.24*$r),202,54)
        }
        'hearts' {
          $fill.Color = [Drawing.Color]::FromArgb($alpha, 255,(95+($i%3)*28),152)
          $path.AddBezier($x,($y-0.48*$r), ($x-0.78*$r),($y-1.38*$r), ($x-1.74*$r),($y-0.25*$r), $x,($y+$r))
          $path.AddBezier($x,($y+$r), ($x+1.74*$r),($y-0.25*$r), ($x+0.78*$r),($y-1.38*$r), $x,($y-0.48*$r))
          $path.CloseFigure()
          $G.FillPath($fill,$path)
          $G.DrawPath($edge,$path)
          $G.DrawLine($edge,[float]($x-0.55*$r),[float]($y-0.28*$r),[float]($x-0.46*$r),[float]($y-0.42*$r))
        }
        'stars' {
          $r *= 1 + 0.22*[Math]::Cos(2*$phase)
          $fill.Color = [Drawing.Color]::FromArgb($alpha,255,187,53)
          $q = 0.25*$r
          $path.AddBezier($x,($y-$r), ($x+$q),($y-$q), ($x+$q),($y-$q), ($x+$r),$y)
          $path.AddBezier(($x+$r),$y, ($x+$q),($y+$q), ($x+$q),($y+$q), $x,($y+$r))
          $path.AddBezier($x,($y+$r), ($x-$q),($y+$q), ($x-$q),($y+$q), ($x-$r),$y)
          $path.AddBezier(($x-$r),$y, ($x-$q),($y-$q), ($x-$q),($y-$q), $x,($y-$r))
          $path.CloseFigure()
          $G.FillPath($fill,$path)
          $G.DrawPath($edge,$path)
          $fill.Color = $edge.Color
          $G.FillEllipse($fill,[float]($x-$q),[float]($y-$q),[float](2*$q),[float](2*$q))
        }
        'sleep' {
          if ($side -lt 0) {
            # A small crescent at the left balances the drifting Zs.
            if ($i -ne 0) { continue }
            $x = 38.0
            $y = $baseY - 80 + 5*[Math]::Sin($Frame/4.0)
            $edge.Color = [Drawing.Color]::FromArgb([int](255*$fade),255,255,255)
            $fill.Color = [Drawing.Color]::FromArgb([int](255*$fade),255,215,119)
            $path.AddBezier(($x+4),($y-17), ($x-27),($y-19), ($x-17),($y+28), ($x+16),($y+8))
            $path.AddBezier(($x+16),($y+8), $x,($y+11), ($x-6),($y-6), ($x+4),($y-17))
            $path.CloseFigure()
            $G.FillPath($fill,$path)
            $G.DrawPath($edge,$path)
          } else {
            $r = 5 + 8*$t
            $x = 294 + 11*$t + 5*[Math]::Sin(6*$t)
            $path.AddLine(($x-$r),($y-0.75*$r), ($x+0.75*$r),($y-$r))
            $path.AddLine(($x+0.75*$r),($y-$r), ($x-0.75*$r),($y+$r))
            $path.AddLine(($x-0.75*$r),($y+$r), ($x+$r),($y+0.75*$r))
            $edge.Width = 6.5
            $shine.Width = 3.5
            $shine.Color = [Drawing.Color]::FromArgb($alpha,89,122,209)
            $G.DrawPath($edge,$path)
            $G.DrawPath($shine,$path)
          }
        }
      }
    }
  } finally {
    $path.Dispose()
    $fill.Dispose()
    $edge.Dispose()
    $shine.Dispose()
  }
}
