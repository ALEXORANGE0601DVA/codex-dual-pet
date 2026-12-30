<#
  balance-pet.ps1 — 桌面余额桌宠（逐像素透明的置顶窗口）

  特性：
    · 实时余额显示在脚下的牌子，默认 30 秒刷新一次
    · 按住任意位置拖动，位置会记住（pet-state.json）
    · 点一下：冒一句台词 + 换表情，并立刻刷新余额
    · 余额低于阈值时表情自动变难过；跑任务时写字，闲置时恢复常态
    · 偶尔眨眼；右键有菜单（立即刷新 / 重置位置 / 打个招呼 / 退出）
    · 透明区域不挡鼠标，可以直接点下面的窗口

  用法：
    pwsh -NoProfile -File balance-pet.ps1
    pwsh -NoProfile -File balance-pet.ps1 -RefreshSeconds 60
    pwsh -NoProfile -File balance-pet.ps1 -Preview     # 只渲染合成图到 ./preview 检查外观
    pwsh -NoProfile -File balance-pet.ps1 -Headless    # 只查一次余额

  立绘换法：把 assets/pet-*.png 换成你自己的图即可，尺寸按 320x400 出图最贴合。
#>
param(
  [int]$RefreshSeconds = 30,
  [int]$IdleSleepSeconds = 150,
  [int]$LogIntervalSeconds = 1800,
  [switch]$NoBalanceLog,
  [string[]]$CodexProcessNames = @('ChatGPT','Codex'),
  [string]$CodexPathFilter = '*OpenAI.Codex*',
  [switch]$DisableWatchdog,
  [switch]$WatchdogProbe,
  [switch]$Preview,
  [switch]$Headless
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Persist lifecycle and unexpected errors even when launched without a console.
# Log lifecycle metadata and exception diagnostics, without account snapshots.
$script:RuntimeLogFile = if (-not ($Preview -or $Headless -or $WatchdogProbe)) {
  Join-Path ([System.IO.Path]::GetTempPath()) ("balance-pet-runtime-$PID.jsonl")
} else { $null }
$script:CloseCause = 'window-close'

function Write-PetRuntimeLog {
  param([string]$Event, [hashtable]$Details = @{})
  if (-not $script:RuntimeLogFile) { return }
  try {
    $entry = [ordered]@{
      timestamp = [datetime]::UtcNow.ToString('o')
      pid = $PID
      event = $Event
      details = $Details
    }
    $line = ($entry | ConvertTo-Json -Depth 6 -Compress) + [Environment]::NewLine
    [System.IO.File]::AppendAllText($script:RuntimeLogFile, $line, [Text.UTF8Encoding]::new($false))
  } catch { }
}

trap {
  Write-PetRuntimeLog -Event 'unhandled-error' -Details @{
    exception_type = $_.Exception.GetType().FullName
    message = $_.Exception.Message
    script_stack = $_.ScriptStackTrace
    line = $_.InvocationInfo.ScriptLineNumber
  }
  break
}

Write-PetRuntimeLog -Event 'launch' -Details @{ watchdog_enabled = (-not $DisableWatchdog.IsPresent) }

# 单实例锁：允许多个 Codex 会话同时拉桌宠，但同一时间只会有一个真正跑起来
if (-not ($Preview -or $Headless -or $WatchdogProbe)) {
  $script:InstanceMutex = New-Object System.Threading.Mutex($false, 'Local\CodexBalancePet')
  if (-not $script:InstanceMutex.WaitOne(0)) {
    Write-PetRuntimeLog -Event 'duplicate-instance'
    Write-Host '桌宠已经在运行了，新实例直接退出'
    exit 0
  }
}

$script:Root       = $PSScriptRoot
$script:AssetDir   = Join-Path $PSScriptRoot 'assets'
$script:StateFile  = Join-Path $PSScriptRoot 'pet-state.json'
$script:DataDir    = Join-Path $PSScriptRoot 'data'
$script:BalanceLogFile = Join-Path $script:DataDir 'balance-log.csv'
$script:SessionsDir = Join-Path $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }) 'sessions'
$script:CanvasW    = 340
$script:CanvasH    = 562
$script:SpriteW    = 320
$script:SpriteH    = 400
$script:SpriteX    = 10
$script:SpriteY    = 84
$script:AccountCodexRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
$script:AccountScript = $null
foreach ($script:AccountCandidate in @(
    $env:BALANCE_ACCOUNT_SCRIPT,
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'plugin\plugins\balance\account.mjs'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'balance-plugin\plugins\balance\account.mjs'),
    (Join-Path $script:AccountCodexRoot 'local-marketplaces\balance\plugins\balance\account.mjs'),
    (Join-Path $script:AccountCodexRoot 'plugins\cache\local\balance\1.0.0\account.mjs'),
    (Join-Path $PSScriptRoot 'account.mjs')
  )) {
  if ($script:AccountCandidate -and (Test-Path -LiteralPath $script:AccountCandidate)) {
    $script:AccountScript = $script:AccountCandidate; break
  }
}
$script:AccountClientScript = Join-Path $PSScriptRoot 'account-client.ps1'
. $script:AccountClientScript

#region 数据层

function Get-CodexHome {
  $candidates = @()
  if ($env:CODEX_HOME) { $candidates += $env:CODEX_HOME }
  $userHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $env:HOME }
  if ($userHome) { $candidates += (Join-Path $userHome '.codex') }
  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'config.toml'))) { return $candidate }
  }
  return $null
}

function Get-ProviderConfig {
  return Get-AccountClientConfig -AccountScript $script:AccountScript
}

function Get-LiveBalance {
  param([hashtable]$Config)
  return Invoke-AccountClient -Config $Config
}

function Get-AlertThreshold {
  $codexHome = Get-CodexHome
  if (-not $codexHome) { return $null }
  $file = Join-Path $codexHome 'balance-alert.json'
  if (-not (Test-Path -LiteralPath $file)) { return $null }
  try {
    $parsed = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    if ($null -eq $parsed.threshold) { return $null }
    return @{
      Threshold = [double]$parsed.threshold
      Currency  = if ($parsed.currency) { $parsed.currency } else { 'CNY' }
    }
  } catch { return $null }
}

function Get-CurrencySymbol {
  param([string]$Currency)
  switch ($Currency) {
    'CNY' { return '¥' }
    'USD' { return '$' }
    default { return "$Currency " }
  }
}

. (Join-Path $PSScriptRoot 'pet-recovery.ps1')
function Test-CodexRunning {
  return [bool](Get-PetSupervisorGuiSession -ProcessNames $CodexProcessNames -PathFilter $CodexPathFilter)
}

#endregion

if ($WatchdogProbe) {
  Write-Host ('codex running: ' + (Test-CodexRunning))
  exit 0
}

if ($Headless) {
  $config = Get-ProviderConfig
  Get-LiveBalance -Config $config | ConvertTo-Json -Depth 5
  exit 0
}

#region 分层窗口

Add-Type -AssemblyName System.Drawing

$layerCode = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class PetLayer {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int cx; public int cy; }
    [StructLayout(LayoutKind.Sequential, Pack = 1)] public struct BLENDFUNCTION {
        public byte BlendOp; public byte BlendFlags; public byte SourceConstantAlpha; public byte AlphaFormat;
    }
    [StructLayout(LayoutKind.Sequential)] public struct BITMAPINFOHEADER {
        public int biSize; public int biWidth; public int biHeight; public short biPlanes; public short biBitCount;
        public int biCompression; public int biSizeImage; public int biXPelsPerMeter; public int biYPelsPerMeter;
        public int biClrUsed; public int biClrImportant;
    }
    [StructLayout(LayoutKind.Sequential)] public struct BITMAPINFO { public BITMAPINFOHEADER bmiHeader; public uint bmiColors; }

    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr hdc);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr hdc, IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr hdc, ref BITMAPINFO pbmi, uint usage, out IntPtr bits, IntPtr section, uint offset);
    [DllImport("user32.dll", SetLastError = true)] static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr hdcDst, ref POINT pptDst, ref SIZE psize, IntPtr hdcSrc, ref POINT pptSrc, int crKey, ref BLENDFUNCTION pblend, int dwFlags);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll", SetLastError = true)] static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll", SetLastError = true)] static extern int SetWindowLong(IntPtr hWnd, int index, int value);

    const int GWL_EXSTYLE = -20;
    const int WS_EX_LAYERED = 0x00080000;
    const int WS_EX_TOOLWINDOW = 0x00000080;
    const uint ULW_ALPHA = 0x00000002;
    const uint SWP_NOSIZE = 0x0001;
    const uint SWP_NOZORDER = 0x0004;
    const uint SWP_NOACTIVATE = 0x0010;

    public static void MakeLayered(IntPtr hwnd) {
        int style = GetWindowLong(hwnd, GWL_EXSTYLE);
        SetWindowLong(hwnd, GWL_EXSTYLE, style | WS_EX_LAYERED | WS_EX_TOOLWINDOW);
    }

    public static void MoveTo(IntPtr hwnd, int x, int y) {
        SetWindowPos(hwnd, IntPtr.Zero, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    }

    public sealed class PreparedFrame : IDisposable {
        internal IntPtr Handle;
        internal readonly int Width, Height;

        internal readonly IntPtr Bits;
        private byte[] overlay;
        internal readonly HitMap Hit = new HitMap();

        public void SetCharacter(byte[] sprite, int targetSize) {
            if (sprite == null || sprite.Length != 320 * 320 * 4 || targetSize < 224 || targetSize > 384)
                throw new ArgumentException("Invalid character frame");
            int left = (Width - targetSize) / 2;
            if (targetSize == 320) {
                SetUnderlay(sprite, left, 166, 320);
                return;
            }
            // Resize premultiplied pixels, reusing the backing store for the whole clip.
            int length = targetSize * targetSize * 4;
            if (scaled == null || scaled.Length != length) scaled = new byte[length];
            for (int y=0, pos=0; y<targetSize; y++) {
                int sy = Math.Clamp((2*y+1)*320*128/targetSize - 128, 0, 319*256);
                int top = (sy >> 8)*1280, bottom = Math.Min(top+1280,319*1280), dy = sy & 255;
                for (int x=0; x<targetSize; x++) {
                    int sx = Math.Clamp((2*x+1)*320*128/targetSize - 128, 0, 319*256);
                    int l = (sx >> 8)*4, r = Math.Min(l+4, 319*4), dx = sx & 255;
                    for (int c=0; c<4; c++) {
                        int a = sprite[top+l+c]*(256-dx) + sprite[top+r+c]*dx;
                        int b = sprite[bottom+l+c]*(256-dx) + sprite[bottom+r+c]*dx;
                        scaled[pos++] = (byte)((a*(256-dy) + b*dy + 32768) >> 16);
                    }
                }
            }
            SetUnderlay(scaled, left, 166, targetSize);
        }

        // For animated characters the badge, speech and waiting icon stay on top.
        // Reuse the DIB and the shared staging buffer between frames.
        public void SetUnderlay(byte[] sprite, int x, int y, int size) {
            if (Handle == IntPtr.Zero) throw new ObjectDisposedException(nameof(PreparedFrame));
            if (size <= 0 || size > Width || size > Height || x < 0 || y < 0 ||
                x > Width - size || y > Height - size || sprite.Length != size * size * 4)
                throw new ArgumentException("Invalid sprite bounds");
            int length = checked(Width * Height * 4);
            if (overlay == null) {
                overlay = new byte[length];
                Marshal.Copy(Bits, overlay, 0, length);
            }
            if (pixelBuffer == null || pixelBuffer.Length != length) pixelBuffer = new byte[length];
            byte[] dest = pixelBuffer;
            Buffer.BlockCopy(overlay, 0, dest, 0, length);
            int src = 0;
            for (int row = 0; row < size; row++) {
                int i = ((row + y) * Width + x) * 4;
                for (int end = i + size * 4; i < end; i += 4, src += 4) {
                    int a = sprite[src + 3];
                    if (a == 0) continue;
                    int through = 255 - dest[i + 3];
                    if (through == 0) continue;
                    // Resizing video can leave RGB noise in nearly transparent pixels.
                    for (int ch = 0; ch < 3; ch++)
                        dest[i + ch] += (byte)((Math.Min((int)sprite[src + ch], a) * through + 127) / 255);
                    dest[i + 3] += (byte)((a * through + 127) / 255);
                }
            }
            Hit.Sample(dest, Width, Height);
            Marshal.Copy(dest, 0, Bits, length);
        }

        internal PreparedFrame(IntPtr handle, IntPtr bits, int width, int height) {
            Handle = handle;
            Bits = bits;
            Width = width;
            Height = height;
        }

        public void Dispose() {
            if (Handle == IntPtr.Zero) return;
            DeleteObject(Handle);
            Handle = IntPtr.Zero;
        }
    }

    // Each DIB owns its copy. Only the temporary bytes used for premultiplication
    // are shared across frames on the rendering thread.
    [ThreadStatic] private static byte[] pixelBuffer;
    [ThreadStatic] private static byte[] scaled;

    // A window can intersect the monitor while all clickable pixels are off screen.
    // Save a small grid of alpha samples per prepared frame. No DIB reads after Dispose.
    internal sealed class HitMap {
        public int Width, Height;
        public byte[] Data;
        public void Sample(byte[] pixels, int width, int height) {
            Width = width / 8;
            Height = height / 8;
            if (Data == null) Data = new byte[Width * Height];
            for (int y = 0; y < Height; y++)
                for (int x = 0; x < Width; x++)
                    Data[y * Width + x] = pixels[4 * ((8*y+4)*width + 8*x+4) + 3];
        }
    }
    static HitMap currentHit;
    public static bool CanGrab(Rectangle area) {
        var hit = currentHit;
        if (hit == null) return true; // First paint will refine the estimate.
        int w = hit.Width;
        int bottom = Math.Min(area.Bottom / 8, hit.Height);
        int right = Math.Min(area.Right / 8, w);
        // Ignore temporary speech bubbles. Require a patch of solid samples.
        for (int y = Math.Max(22, (area.Top+7)/8); y+2 < bottom; y++) {
            int run = 0;
            for (int x = Math.Max(0, (area.Left+7)/8); x < right; x++) {
                int i = y*w+x;
                if (hit.Data[i] >= 64 && hit.Data[i+w] >= 64 && hit.Data[i+2*w] >= 64) {
                    if (++run == 3) return true;
                } else run = 0;
            }
        }
        return false;
    }

    public static PreparedFrame Prepare(Bitmap bitmap) {
        int w = bitmap.Width;
        int h = bitmap.Height;
        BITMAPINFO bmi = new BITMAPINFO();
        bmi.bmiHeader.biSize = Marshal.SizeOf(typeof(BITMAPINFOHEADER));
        bmi.bmiHeader.biWidth = w;
        bmi.bmiHeader.biHeight = -h;
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = 0;

        IntPtr bits;
        IntPtr handle = CreateDIBSection(IntPtr.Zero, ref bmi, 0, out bits, IntPtr.Zero, 0);
        if (handle == IntPtr.Zero) throw new Exception("CreateDIBSection failed");
        try {
            BitmapData data = bitmap.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try {
                int rowBytes = w * 4;
                int length = checked(rowBytes * h);
                if (pixelBuffer == null || pixelBuffer.Length != length) pixelBuffer = new byte[length];
                byte[] pixels = pixelBuffer;
                if (data.Stride == rowBytes) {
                    Marshal.Copy(data.Scan0, pixels, 0, pixels.Length);
                } else {
                    for (int row = 0; row < h; row++) {
                        Marshal.Copy(IntPtr.Add(data.Scan0, row * data.Stride), pixels, row * rowBytes, rowBytes);
                    }
                }
                for (int i = 0; i < pixels.Length; i += 4) {
                    byte alpha = pixels[i + 3];
                    pixels[i] = (byte)(pixels[i] * alpha / 255);
                    pixels[i + 1] = (byte)(pixels[i + 1] * alpha / 255);
                    pixels[i + 2] = (byte)(pixels[i + 2] * alpha / 255);
                }
                Marshal.Copy(pixels, 0, bits, pixels.Length);
            } finally {
                bitmap.UnlockBits(data);
            }
            var frame = new PreparedFrame(handle, bits, w, h);
            frame.Hit.Sample(pixelBuffer, w, h);
            return frame;
        } catch {
            DeleteObject(handle);
            throw;
        }
    }

    public static void Push(IntPtr hwnd, PreparedFrame frame, int x, int y) {
        if (frame.Handle == IntPtr.Zero) throw new ObjectDisposedException(nameof(PreparedFrame));
        IntPtr screenDc = GetDC(IntPtr.Zero);
        IntPtr memDc = CreateCompatibleDC(screenDc);
        try {
            if (memDc == IntPtr.Zero) throw new Exception("CreateCompatibleDC failed");
            IntPtr previous = SelectObject(memDc, frame.Handle);
            if (previous == IntPtr.Zero || previous == new IntPtr(-1)) throw new Exception("SelectObject failed");
            POINT destination = new POINT(); destination.X = x; destination.Y = y;
            SIZE size = new SIZE(); size.cx = frame.Width; size.cy = frame.Height;
            POINT sourcePoint = new POINT(); sourcePoint.X = 0; sourcePoint.Y = 0;
            BLENDFUNCTION blend = new BLENDFUNCTION();
            blend.BlendOp = 0; blend.BlendFlags = 0; blend.SourceConstantAlpha = 255; blend.AlphaFormat = 1;

            try {
                if (!UpdateLayeredWindow(hwnd, screenDc, ref destination, ref size, memDc, ref sourcePoint, 0, ref blend, (int)ULW_ALPHA)) {
                    throw new Exception("UpdateLayeredWindow failed: " + Marshal.GetLastWin32Error());
                }
                currentHit = frame.Hit;
            } finally {
                SelectObject(memDc, previous);
            }
        } finally {
            if (memDc != IntPtr.Zero) DeleteDC(memDc);
            if (screenDc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, screenDc);
        }
    }
}
'@

Add-Type -TypeDefinition $layerCode -Language CSharp -ReferencedAssemblies @(
  [System.Drawing.Bitmap].Assembly.Location,
  [System.Drawing.Rectangle].Assembly.Location
)

$artCode = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class PetArt {
    public static int[] AlphaBounds(Bitmap bmp, int threshold, bool requireCutout = false) {
        bool hasClear = false;
        int w = bmp.Width, h = bmp.Height;
        BitmapData data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try {
            int stride = Math.Abs(data.Stride);
            // The look gallery can contain large cutouts. Keep only one row.
            byte[] buffer = new byte[stride];
            int minX = w, minY = h, maxX = -1, maxY = -1;
            for (int y = 0; y < h; y++) {
                Marshal.Copy(IntPtr.Add(data.Scan0,y*data.Stride),buffer,0,stride);
                for (int x = 0; x < w; x++) {
                    if (buffer[x * 4 + 3] > threshold) {
                        if (x < minX) minX = x;
                        if (x > maxX) maxX = x;
                        if (y < minY) minY = y;
                        if (y > maxY) maxY = y;
                    } else { hasClear = true; }
                }
            }
            if (requireCutout && (maxX < 0 || !hasClear)) throw new ArgumentException("Expected a visible cutout.");
            if (maxX < 0) return new int[] { 0, 0, w, h };
            return new int[] { minX, minY, maxX - minX + 1, maxY - minY + 1 };
        } finally {
            bmp.UnlockBits(data);
        }
    }
}
'@

Add-Type -TypeDefinition $artCode -Language CSharp -ReferencedAssemblies @(
  [System.Drawing.Bitmap].Assembly.Location,
  [System.Drawing.Rectangle].Assembly.Location
)

#endregion

#region 素材与配色

. (Join-Path $PSScriptRoot 'sprite-frames.ps1')
. (Join-Path $PSScriptRoot 'bailong.ps1')
. (Join-Path $PSScriptRoot 'fish.ps1')
. (Join-Path $PSScriptRoot 'fish-effects.ps1')
. (Join-Path $PSScriptRoot 'hajimi.ps1')

function Import-Bitmap {
  # 读进内存副本，避免运行时锁住 assets 里的文件（否则换立绘会被占用挡住）
  param([string]$Path)
  $loaded = [System.Drawing.Bitmap]::FromFile($Path)
  try {
    $copy = New-Object System.Drawing.Bitmap($loaded.Width, $loaded.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $graphics = [System.Drawing.Graphics]::FromImage($copy)
    $graphics.DrawImageUnscaled($loaded, 0, 0)
    $graphics.Dispose()
    return $copy
  } finally {
    $loaded.Dispose()
  }
}

$script:Sprites = @{}
$script:SubjectBounds = $null
$script:LookFiles = @()
$script:LookIndex = 0
$script:WorkingAtlas = $null
$script:WorkingBounds = @()
$script:WorkingCellW = 0
$script:WorkingCellH = 0

$workingAtlasPath = Join-Path $script:AssetDir 'pet-working-atlas-v1.png'
if (Test-Path -LiteralPath $workingAtlasPath) {
  $script:WorkingAtlas = Import-Bitmap -Path $workingAtlasPath
  $script:WorkingCellW = [int]($script:WorkingAtlas.Width / 2)
  $script:WorkingCellH = [int]($script:WorkingAtlas.Height / 2)
  foreach ($frameIndex in 0..3) {
    $cell = [System.Drawing.Rectangle]::new(($frameIndex % 2) * $script:WorkingCellW,
      [int][Math]::Floor($frameIndex / 2) * $script:WorkingCellH, $script:WorkingCellW, $script:WorkingCellH)
    $cellBitmap = $script:WorkingAtlas.Clone($cell, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try { $script:WorkingBounds += ,([PetArt]::AlphaBounds($cellBitmap, 8)) }
    finally { $cellBitmap.Dispose() }
  }
}

# 默认形象排首位，其余按文件名排列。
$script:LookFiles = @(Get-PetLookFiles -AssetDirectory $script:AssetDir)
if ($script:LookFiles.Count -eq 0) {
  throw "缺少立绘：$script:AssetDir 里既没有 pet-base.png，也没有 pet-look-*.png"
}

# 表情真图：有就换脸，没有就用当前形象 + 程序化特效
foreach ($name in 'happy', 'sad', 'sleepy') {
  $file = Join-Path $script:AssetDir ("pet-$name.png")
  if (Test-Path -LiteralPath $file) { $script:Sprites[$name] = Import-Bitmap -Path $file }
}

function Set-Look {
  param([string]$File)
  if (-not $File) { return $false }
  # A failed selection must leave the previous sprite set and its animation intact.
  $next = @{}
  try {
    $resolved = (Resolve-Path -LiteralPath $File -ErrorAction Stop).Path
    $index = [array]::IndexOf($script:LookFiles, $resolved)
    if ($index -lt 0) { return $false }
    $next.base = Import-Bitmap -Path $resolved
    $framePaths = Get-PetLookFramePaths -LookPath $resolved
    foreach ($key in $framePaths.Keys) { $next[$key] = Import-Bitmap -Path $framePaths[$key] }
    $normalSprite = if ($next.normal) { $next.normal } else { $next.base }
    $bounds = [PetArt]::AlphaBounds($normalSprite, 8)
  } catch {
    foreach ($sprite in $next.Values) { $sprite.Dispose() }
    return $false
  }
  foreach ($key in 'base','normal','blink') {
    if ($script:Sprites.ContainsKey($key)) {
      $script:Sprites[$key].Dispose()
      $script:Sprites.Remove($key)
    }
    if ($next[$key]) { $script:Sprites[$key] = $next[$key] }
  }
  $script:SubjectBounds = $bounds
  $script:LookIndex = $index
  return $true
}

$script:FishActions = Get-FishActions
foreach ($file in $script:LookFiles) { if (Set-Look -File $file) { break } }
if (-not $script:Sprites.base) { throw '没有可读取的大肥鱼形象' }

$script:Color = @{
  Ok      = [System.Drawing.Color]::FromArgb(74, 222, 154)
  Refresh = [System.Drawing.Color]::FromArgb(110, 192, 255)
  Low     = [System.Drawing.Color]::FromArgb(255, 146, 74)
  Error   = [System.Drawing.Color]::FromArgb(255, 104, 104)
  Badge   = [System.Drawing.Color]::FromArgb(196, 22, 26, 40)
  BadgeEd = [System.Drawing.Color]::FromArgb(70, 255, 255, 255)
  Text    = [System.Drawing.Color]::FromArgb(240, 244, 252)
  Bubble  = [System.Drawing.Color]::FromArgb(246, 255, 255, 255)
  BubbleEd = [System.Drawing.Color]::FromArgb(255, 214, 221, 240)
  BubbleTx = [System.Drawing.Color]::FromArgb(255, 30, 36, 60)
}

$script:FontBadge  = New-Object System.Drawing.Font('Microsoft YaHei UI', 20, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
$script:FontBubble = New-Object System.Drawing.Font('Microsoft YaHei UI', 10.5)
$script:FontStats  = New-Object System.Drawing.Font('Microsoft YaHei UI', 14, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)

#region 用量统计与余额记录

. (Join-Path $PSScriptRoot 'usage-reader.ps1')
. (Join-Path $PSScriptRoot 'task-activity.ps1')
Initialize-TaskActivity -SessionsDirectory $script:SessionsDir -CodexDirectory (Get-CodexHome)

function Format-Count {
  param([double]$Value)
  if ($Value -ge 1000000) { return ('{0:N1}M' -f ($Value / 1000000)) }
  if ($Value -ge 1000) { return ('{0:N0}k' -f ($Value / 1000)) }
  return ('{0:N0}' -f $Value)
}

function Get-HourlyCost {
  param([switch]$LastLoggedAt)
  if ($NoBalanceLog) { return }
  $state = $script:State
  if ($state.AccountKind -ne 'balance' -or $state.LastError -or (-not $LastLoggedAt -and $state.Currency -ne 'CNY')) { return }
  try {
    $file = [IO.FileInfo]::new($script:BalanceLogFile)
    if (-not $file.Exists -or $file.Length -eq 0) { $state.BalanceHistory = $null; return }
    # Parse the CSV only when it changes. Store endpoints per account and
    # currency, not a copy of every sample. Export-Csv quotes the timestamp.
    $stamp = "$($file.FullName)|$($file.CreationTimeUtc.Ticks)|$($file.LastWriteTimeUtc.Ticks)|$($file.Length)"
    $cache = $state.BalanceHistory
    if (-not $cache -or $cache.Stamp -cne $stamp) {
      $series = @{}
      $culture = [Globalization.CultureInfo]::InvariantCulture
      Import-Csv -LiteralPath $file.FullName -Encoding utf8 -ErrorAction Stop | ForEach-Object {
        $at = [datetime]::MinValue
        $amount = 0.0
        if ($_.source -like 'auto|*' -and $_.currency -and
            [datetime]::TryParseExact($_.timestamp, 'yyyy-MM-dd HH:mm:ss', $culture, [Globalization.DateTimeStyles]::None, [ref]$at) -and
            [double]::TryParse($_.balance, [Globalization.NumberStyles]::Float, $culture, [ref]$amount)) {
          $key = $_.currency + '|' + $_.source
          if (-not $series.ContainsKey($key)) { $series[$key] = @{ Start=$at; Initial=$amount } }
          $series[$key].End = $at
          $series[$key].Latest = $amount
        }
      }
      $cache = @{ Stamp=$stamp; Series=$series }
      $state.BalanceHistory = $cache
    }
    $row = $cache.Series[$state.Currency + '|auto|' + $state.AccountSource]
    if (-not $row) { return }
    if ($LastLoggedAt) { return $row.End }
    $minutes = ($row.End - $row.Start).TotalMinutes
    $spent = $row.Initial - $row.Latest
    if ($minutes -ge 10 -and $spent -gt 0) { return [Math]::Round($spent / $minutes * 60, 1) }
  } catch { return }
}

function Get-UsageRateText {
  $now = Get-Date
  $cut = $now.AddSeconds(-60)
  $total = 0L
  foreach ($sample in $script:Usage.Recent) {
    if ($sample.t -ge $cut -and $sample.t -le $now) { $total += [long]$sample.output }
  }
  $rate = $total / 60.0
  if ($rate -ge 1000) { return (Format-Count $rate) }
  if ($rate -lt 0.1) { return ('{0:0.##}' -f $rate) }
  return ('{0:0.#}' -f $rate)
}

function Update-StatsText {
  $parts = @()
  if ($script:Usage.Requests -gt 0) {
    $parts += ('用量 ' + (Format-Count ($script:Usage.Input + $script:Usage.Output)))
    if ($script:Usage.Input -gt 0) {
      $parts += ('缓存 ' + ('{0:P0}' -f ($script:Usage.Cached / $script:Usage.Input)))
    }
  }
  $parts += ((Get-UsageRateText) + ' tok/s')
  $cost = Get-HourlyCost
  if ($cost) { $parts += ('¥' + $cost + '/h') }
  $script:State.StatsText = ($parts -join '｜')
}

function Get-UsageDetail {
  $cacheRatio = 0
  if ($script:Usage.Input -gt 0) { $cacheRatio = $script:Usage.Cached / $script:Usage.Input }
  $lines = @(
    ('本会话 输入 ' + (Format-Count $script:Usage.Input) + '（缓存 ' + ('{0:P0}' -f $cacheRatio) + '）'),
    ('输出 ' + (Format-Count $script:Usage.Output) + '（推理 ' + (Format-Count $script:Usage.Reasoning) + '）'),
    ('缓存命中 ' + (Format-Count $script:Usage.Cached) + ' / 输入 ' + (Format-Count $script:Usage.Input)),
    ($script:Usage.Requests.ToString() + ' 次请求'),
    ('近 1 分钟输出 ' + (Get-UsageRateText) + ' tok/s')
  )
  $cost = Get-HourlyCost
  if ($cost) { $lines += ('按记录推算 ' + '¥' + $cost + ' / 小时') }
  return ($lines -join '；')
}

function Write-BalanceLog {
  param([switch]$Force)
  if ($NoBalanceLog) { return }
  if ($script:State.AccountKind -ne 'balance' -or $null -eq $script:State.BalanceValue -or $script:State.LastError -or $script:State.IsRefreshing) { return }
  try {
    $now = Get-Date
    if (-not $Force) {
      $last = Get-HourlyCost -LastLoggedAt
      if ($null -ne $last) {
        $age = ($now - $last).TotalSeconds
        if ($age -ge 0 -and $age -lt $LogIntervalSeconds) { return }
      }
    }
    [void][IO.Directory]::CreateDirectory($script:DataDir)
    $file = [IO.FileInfo]::new($script:BalanceLogFile)
    if (-not $file.Exists -or $file.Length -eq 0) {
      'timestamp,balance,currency,source,window' | Set-Content -LiteralPath $script:BalanceLogFile -Encoding utf8
    }
    $row = [pscustomobject][ordered]@{
      timestamp = $now.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
      balance = $script:State.BalanceValue.ToString([Globalization.CultureInfo]::InvariantCulture)
      currency = $script:State.Currency
      source = 'auto|' + $script:State.AccountSource
      window = "$($script:BaseX),$($script:BaseY)"
    }
    $row | Export-Csv -LiteralPath $script:BalanceLogFile -Append -NoTypeInformation -Encoding utf8
    $script:State.BalanceHistory = $null
  } catch { }
}

#endregion

$script:Lines = @(
  '余额还有 {b} 哦～',
  '人家一直帮你盯着余额呢',
  '点我就能立刻查一次余额',
  '今天的余额也记好啦',
  '主人，要不要喝杯茶？',
  '{b}，还够用一阵子～',
  '记账小能手在此！'
)
$script:LowLines = @(
  '余额只剩 {b} 啦…',
  '该充值了，不然要断粮了…',
  '呜呜，钱包越来越轻了'
)

#endregion

#region 合帧

function New-RoundedPath {
  param([double]$X, [double]$Y, [double]$W, [double]$H, [double]$R)
  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = $R * 2
  $path.AddArc([float]$X, [float]$Y, [float]$d, [float]$d, 180, 90)
  $path.AddArc([float]($X + $W - $d), [float]$Y, [float]$d, [float]$d, 270, 90)
  $path.AddArc([float]($X + $W - $d), [float]($Y + $H - $d), [float]$d, [float]$d, 0, 90)
  $path.AddArc([float]$X, [float]($Y + $H - $d), [float]$d, [float]$d, 90, 90)
  $path.CloseFigure()
  return $path
}

function Draw-Sparkle {
  param($G, [double]$X, [double]$Y, [double]$Size, [System.Drawing.Color]$Color)
  $pen = New-Object System.Drawing.Pen($Color, [float]([Math]::Max(1.5, $Size * 0.14)))
  $pen.StartCap = 'Round'
  $pen.EndCap = 'Round'
  $G.DrawLine($pen, [float]($X - $Size / 2), [float]$Y, [float]($X + $Size / 2), [float]$Y)
  $G.DrawLine($pen, [float]$X, [float]($Y - $Size / 2), [float]$X, [float]($Y + $Size / 2))
  $core = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $G.FillEllipse($core, [float]($X - $Size * 0.13), [float]($Y - $Size * 0.13), [float]($Size * 0.26), [float]($Size * 0.26))
  $pen.Dispose()
  $core.Dispose()
}

function Draw-Teardrop {
  param($G, [double]$X, [double]$Y, [double]$Size, [System.Drawing.Color]$Color)
  $brush = New-Object System.Drawing.SolidBrush($Color)
  $G.FillEllipse($brush, [float]($X - $Size / 2), [float]$Y, [float]$Size, [float]($Size * 1.2))
  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $points = [System.Drawing.PointF[]]@(
    [System.Drawing.PointF]::new([float]($X - $Size * 0.34), [float]($Y + $Size * 0.3)),
    [System.Drawing.PointF]::new([float]($X + $Size * 0.34), [float]($Y + $Size * 0.3)),
    [System.Drawing.PointF]::new([float]$X, [float]($Y - $Size * 0.5))
  )
  $path.AddPolygon($points)
  $G.FillPath($brush, $path)
  $bright = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(190, 255, 255, 255))
  $G.FillEllipse($bright, [float]($X - $Size * 0.28), [float]($Y + $Size * 0.35), [float]($Size * 0.26), [float]($Size * 0.3))
  $brush.Dispose()
  $bright.Dispose()
  $path.Dispose()
}

function Draw-ExpressionEffect {
  param($G, [string]$Expression, [int]$Bob, [switch]$Bailong)

  # 用主体范围来定位特效，换任何立绘都能跟着走
  $x = $script:SubjectBounds[0] + $script:SpriteX
  $y = $script:SubjectBounds[1] + $script:SpriteY + $Bob
  $w = $script:SubjectBounds[2]
  $h = $script:SubjectBounds[3]
  if ($Bailong) {
    $x = $script:SpriteX
    $y = 176
    $w = $h = $script:SpriteW
  }

  switch ($Expression) {
    'waiting' {
      $diameter = 32
      $left = [Math]::Min($script:CanvasW - $diameter - 4, $x + $w * 0.78)
      $top = [Math]::Max(174, $y + $h * 0.06 - $diameter / 2)
      $circle = [Drawing.RectangleF]::new($left, $top, $diameter, $diameter)
      $fill = [Drawing.SolidBrush]::new($script:Color.Bubble)
      $edge = [Drawing.Pen]::new($script:Color.BubbleEd, 2)
      $ink = [Drawing.SolidBrush]::new($script:Color.BubbleTx)
      $format = [Drawing.StringFormat]::new()
      try {
        $format.Alignment = $format.LineAlignment = 'Center'
        $G.FillEllipse($fill, $circle)
        $G.DrawEllipse($edge, $circle.X, $circle.Y, $circle.Width, $circle.Height)
        $G.DrawString('?', $script:FontBadge, $ink, $circle, $format)
      } finally {
        $format.Dispose(); $ink.Dispose(); $edge.Dispose(); $fill.Dispose()
      }
    }
    'happy' {
      Draw-Sparkle -G $G -X ($x - 4) -Y ($y + $h * 0.08) -Size 20 -Color ([System.Drawing.Color]::FromArgb(255, 255, 214, 92))
      Draw-Sparkle -G $G -X ($x + $w + 4) -Y ($y + $h * 0.16) -Size 15 -Color ([System.Drawing.Color]::FromArgb(255, 255, 200, 120))
      Draw-Sparkle -G $G -X ($x + $w * 0.08) -Y ($y - 4) -Size 12 -Color ([System.Drawing.Color]::FromArgb(255, 255, 226, 150))
      Draw-Sparkle -G $G -X ($x + $w * 0.92) -Y ($y + $h * 0.02) -Size 10 -Color ([System.Drawing.Color]::FromArgb(255, 255, 236, 180))
    }
    'sad' {
      Draw-Teardrop -G $G -X ($x + $w * 0.16) -Y ($y + $h * 0.30) -Size 13 -Color ([System.Drawing.Color]::FromArgb(220, 130, 200, 255))
      Draw-Teardrop -G $G -X ($x + $w * 0.10) -Y ($y + $h * 0.40) -Size 8 -Color ([System.Drawing.Color]::FromArgb(200, 150, 214, 255))
    }
    'sleepy' {
      $font1 = New-Object System.Drawing.Font('Segoe UI', 20, [System.Drawing.FontStyle]::Bold)
      $font2 = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
      $font3 = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
      $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235, 150, 190, 255))
      $G.DrawString('z', $font1, $brush, [float]($x + $w * 0.70), [float]($y - 6))
      $G.DrawString('z', $font2, $brush, [float]($x + $w * 0.88), [float]($y - 26))
      $G.DrawString('z', $font3, $brush, [float]($x + $w * 1.00), [float]($y - 42))
      $font1.Dispose(); $font2.Dispose(); $font3.Dispose(); $brush.Dispose()
    }
  }
}

function Draw-FishSprite {
  param($G, [string]$Expression, [int]$AnimationFrame, [int]$Bob)
  # 立绘：有对应表情图就用表情图，否则用主立绘 + 情绪特效
  # 缺少当前形象的闭眼帧时保留其常态，不压扁身体或换成其他角色姿势。
  $renderExpression = if ($Expression -eq 'blink' -and -not $script:Sprites.ContainsKey('blink')) { 'normal' } else { $Expression }
  if ($Expression -eq 'waiting') { $renderExpression = 'normal' }
  $isWorking = $Expression -eq 'working' -and $null -ne $script:WorkingAtlas
  $dedicated = $isWorking -or $script:Sprites.ContainsKey($renderExpression)
  if ($isWorking) {
    $sprite = $script:WorkingAtlas
  } elseif ($dedicated) {
    $sprite = $script:Sprites[$renderExpression]
  } elseif ($script:Sprites.ContainsKey('base')) {
    $sprite = $script:Sprites['base']
  } else {
    $sprite = $script:Sprites['normal']
  }

  $rotate = 0.0
  $squash = 1.0
  if (-not $dedicated) {
    switch ($Expression) {
      'sad'    { $rotate = -2.0 }
      'happy'  { $squash = 1.02 }
      'sleepy' { $squash = 0.985 }
    }
  }

  $pivotX = $script:SpriteX + $script:SpriteW / 2
  $pivotY = $script:SpriteY + $script:SpriteH + $Bob
  if ($rotate -ne 0 -or $squash -ne 1.0) {
    $g.TranslateTransform([float]$pivotX, [float]$pivotY)
    if ($rotate -ne 0) { $g.RotateTransform([float]$rotate) }
    if ($squash -ne 1.0) { $g.ScaleTransform(1.0, [float]$squash) }
    $g.TranslateTransform([float](-$pivotX), [float](-$pivotY))
  }
  if ($isWorking) {
    $index = $AnimationFrame % 4
    $bounds = $script:WorkingBounds[$index]
    $maxWidth = ($script:WorkingBounds | ForEach-Object { $_[2] } | Measure-Object -Maximum).Maximum
    $scale = $script:SpriteW / [double]$maxWidth
    # Anchor the desk to one baseline; transparent atlas margins must not cause jitter.
    $dest = [System.Drawing.RectangleF]::new(
      [float]($script:CanvasW / 2 - ($bounds[0] + $bounds[2] / 2) * $scale),
      [float]($script:SpriteY + $script:SpriteH + $Bob - ($bounds[1] + $bounds[3]) * $scale),
      [float]($script:WorkingCellW * $scale), [float]($script:WorkingCellH * $scale))
    $src = [System.Drawing.RectangleF]::new(
      [float](($index % 2) * $script:WorkingCellW),
      [float]([int][Math]::Floor($index / 2) * $script:WorkingCellH),
      [float]$script:WorkingCellW, [float]$script:WorkingCellH)
    $g.DrawImage($sprite, $dest, $src, [System.Drawing.GraphicsUnit]::Pixel)
  } else {
    $g.DrawImage($sprite, $script:SpriteX, ($script:SpriteY + $Bob), $script:SpriteW, $script:SpriteH)
  }
  $g.ResetTransform()

  if (-not $dedicated -and $Expression -ne 'waiting') {
    if ($script:Layout) {
      $g.TranslateTransform($script:Layout.BodyX, $script:Layout.BodyY)
      $g.ScaleTransform($script:Layout.Body, $script:Layout.Body)
    }
    Draw-ExpressionEffect -G $g -Expression $Expression -Bob $Bob
  }
}

function Get-PetLayout {
  param([int]$BodyPercent, [int]$BadgePercent)
  if ($BodyPercent -notin 70,85,100,120) { $BodyPercent=100 }
  if ($BadgePercent -notin 70,85,100,120) { $BadgePercent=100 }
  $body=$BodyPercent/100.0
  $badge=$BadgePercent/100.0
  $width=[int](340 * [Math]::Max(1.0, [Math]::Max($body, $badge)))
  $side=[int](320 * $body)
  $base=164 + $side
  return @{
    Width=$width; Height=[int]($base + 78 * $badge); Side=$side
    Body=[float]$body; BodyX=[float]($width/2 - 170*$body); BodyY=[float]($base - 484*$body)
    Badge=[float]$badge; BadgeX=[float]($width/2 - 170*$badge); BadgeY=[float]($base - 484*$badge)
  }
}

function New-PetFrame {
  param(
    [string]$Expression = 'normal',
    [string]$Bubble = '',
    [string]$BalanceText = '—',
    [string]$StatusColor = 'Ok',
    [int]$Bob = 0,
    [int]$AnimationFrame = 0,
    [ref]$BadgeBounds,
    [switch]$OverlayOnly
  )

  # Keep the original 340 x 562 design grid. The body and badge have independent transforms.
  $layout = $script:Layout
  if (-not $layout) { $layout = Get-PetLayout 100 100 }
  $bitmap = [Drawing.Bitmap]::new($layout.Width, $layout.Height, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bitmap)
  $g.SmoothingMode = 'AntiAlias'
  $g.TextRenderingHint = 'AntiAliasGridFit'
  $g.InterpolationMode = 'HighQualityBicubic'
  $g.Clear([System.Drawing.Color]::Transparent)

  if (-not $OverlayOnly) {
    $g.TranslateTransform($layout.BodyX, $layout.BodyY)
    $g.ScaleTransform($layout.Body, $layout.Body)
    if ($script:State.Character -eq 'hajimi') {
      Draw-HajimiSprite -G $g -Expression $Expression -Bob $Bob
    } else {
      Draw-FishSprite -G $g -Expression $Expression -AnimationFrame $AnimationFrame -Bob $Bob
    }
  }
  if (-not $OverlayOnly -and $script:State.FishAction.Effect) {
    $g.ResetTransform()
    $g.TranslateTransform($layout.BodyX, $layout.BodyY)
    $g.ScaleTransform($layout.Body, $layout.Body)
    Draw-FishAccent -G $g -Effect $script:State.FishAction.Effect -Frame $AnimationFrame -Bounds $script:State.FishAction.Bounds
  }
  if ($Expression -eq 'waiting' -or (($script:State.FishAction -or $script:State.HajimiAction -or $script:State.Character -eq 'hajimi') -and $script:State.TaskWaiting)) {
    $g.ResetTransform()
    $g.TranslateTransform($layout.BodyX, $layout.BodyY)
    $g.ScaleTransform($layout.Body, $layout.Body)
    Draw-ExpressionEffect -G $g -Expression $Expression -Bob $Bob -Bailong:($OverlayOnly -or $script:State.Character -eq 'hajimi')
  }
  $g.ResetTransform()
  $g.TranslateTransform([float](($layout.Width - $script:CanvasW) / 2), 0)

  # 台词气泡
  if ($Bubble) {
    $natural = $g.MeasureString($Bubble, $script:FontBubble)
    $bubbleW = [Math]::Min($script:CanvasW - 24, [Math]::Max(140, $natural.Width + 30))
    $textWidth = $bubbleW - 26
    $size = $g.MeasureString($Bubble, $script:FontBubble, [int]$textWidth)
    $bubbleH = $size.Height + 22
    $bubbleX = [Math]::Round(($script:CanvasW - $bubbleW) / 2)
    $bubbleBase = 158
    if ($script:State.FishAction.Bounds -and $Bubble -ceq $script:State.FishAction.Line) {
      $head = $layout.BodyY + ($script:SpriteY + $script:State.FishAction.Bounds[1]) * $layout.Body
      $bubbleBase = [Math]::Min(158, [int]$head - 20)
    }
    $bubbleY = [Math]::Max(6, $bubbleBase - $bubbleH)

    $tail = New-Object System.Drawing.Drawing2D.GraphicsPath
    $tailCenter = $bubbleX + $bubbleW / 2
    $tailPoints = [System.Drawing.PointF[]]@(
      [System.Drawing.PointF]::new([float]($tailCenter - 14), [float]($bubbleY + $bubbleH - 1)),
      [System.Drawing.PointF]::new([float]($tailCenter + 14), [float]($bubbleY + $bubbleH - 1)),
      [System.Drawing.PointF]::new([float]($tailCenter + 3), [float]($bubbleY + $bubbleH + 13))
    )
    $tail.AddPolygon($tailPoints)

    $bubbleBrush = New-Object System.Drawing.SolidBrush($script:Color.Bubble)
    $bubblePen = New-Object System.Drawing.Pen($script:Color.BubbleEd, 2)
    $body = New-RoundedPath -X $bubbleX -Y $bubbleY -W $bubbleW -H $bubbleH -R 14
    $g.FillPath($bubbleBrush, $body)
    $g.DrawPath($bubblePen, $body)
    $g.FillPath($bubbleBrush, $tail)
    $g.DrawLine($bubblePen, [float]($tailCenter - 13), [float]($bubbleY + $bubbleH - 1), [float]($tailCenter + 13), [float]($bubbleY + $bubbleH - 1))

    $textRect = New-Object System.Drawing.RectangleF([float]($bubbleX + 13), [float]($bubbleY + 11), [float]$textWidth, [float]($bubbleH - 20))
    $textBrush = New-Object System.Drawing.SolidBrush($script:Color.BubbleTx)
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = 'Center'
    $g.DrawString($Bubble, $script:FontBubble, $textBrush, $textRect, $format)

    $format.Dispose(); $textBrush.Dispose(); $bubbleBrush.Dispose(); $bubblePen.Dispose(); $body.Dispose(); $tail.Dispose()
  }

  # 脚下余额牌
  $g.ResetTransform()
  $g.TranslateTransform($layout.BadgeX, $layout.BadgeY)
  $g.ScaleTransform($layout.Badge, $layout.Badge)
  $badgeFormat = [System.Drawing.StringFormat]::GenericTypographic.Clone()
  $badgeFormat.FormatFlags = $badgeFormat.FormatFlags -bor [System.Drawing.StringFormatFlags]::NoWrap
  $badgeFormat.LineAlignment = 'Center'
  $badgeFont = $script:FontBadge
  $ownsBadgeFont = $false
  $badgeTextMaxW = $script:CanvasW - 50
  $badgeSize = $g.MeasureString($BalanceText, $badgeFont, 10000, $badgeFormat)
  # Fit the one-line quota label horizontally; vertical layout uses actual font metrics.
  for ($fontPixels = 19; $badgeSize.Width -gt $badgeTextMaxW -and $fontPixels -ge 14; $fontPixels--) {
    if ($ownsBadgeFont) { $badgeFont.Dispose() }
    $badgeFont = New-Object System.Drawing.Font('Microsoft YaHei UI', $fontPixels, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $ownsBadgeFont = $true
    $badgeSize = $g.MeasureString($BalanceText, $badgeFont, 10000, $badgeFormat)
  }
  $showStats = [bool]($script:State.ShowStats -and $script:State.StatsText)
  $badgeW = $badgeSize.Width + 44
  $statsFormat = [System.Drawing.StringFormat]::GenericTypographic.Clone()
  $statsFormat.FormatFlags = $statsFormat.FormatFlags -bor [System.Drawing.StringFormatFlags]::NoWrap
  $statsFormat.Alignment = 'Center'
  $statsFormat.LineAlignment = 'Center'
  if ($showStats) {
    $statsSize = $g.MeasureString($script:State.StatsText, $script:FontStats, 10000, $statsFormat)
    $badgeW = [Math]::Max($badgeW, $statsSize.Width + 28)
  }
  $badgeW = [Math]::Round([Math]::Min($badgeW, $script:CanvasW - 10))
  $badgeLineH = [Math]::Ceiling($badgeFont.GetHeight($g)) + 6
  $statsLineH = [Math]::Ceiling($script:FontStats.GetHeight($g)) + 4
  $badgeH = $badgeLineH + 12
  if ($showStats) { $badgeH += $statsLineH + 2 }
  $badgeX = [Math]::Round(($script:CanvasW - $badgeW) / 2)
  $badgeY = [Math]::Min(498, $script:CanvasH - $badgeH - 6)
  if ($null -ne $BadgeBounds) {
    $BadgeBounds.Value = [Drawing.Rectangle]::new(
      [int]($layout.BadgeX + $badgeX * $layout.Badge), [int]($layout.BadgeY + $badgeY * $layout.Badge),
      [int]($badgeW * $layout.Badge), [int]($badgeH * $layout.Badge))
  }

  $badgePath = New-RoundedPath -X $badgeX -Y $badgeY -W $badgeW -H $badgeH -R 17
  $badgeBrush = New-Object System.Drawing.SolidBrush($script:Color.Badge)
  $badgePen = New-Object System.Drawing.Pen($script:Color.BadgeEd, 1.6)
  $g.FillPath($badgeBrush, $badgePath)
  $g.DrawPath($badgePen, $badgePath)

  if ($script:State.IsRefreshing -and -not $script:State.SilentAccountRetry -and $StatusColor -eq 'Ok') {
    $StatusColor = 'Refresh'
  }
  $dotBrush = New-Object System.Drawing.SolidBrush($script:Color[$StatusColor])
  $dotTop = [Math]::Round(6 + ($badgeLineH - 9) / 2)
  $g.FillEllipse($dotBrush, [float]($badgeX + 14), [float]($badgeY + $dotTop), 9, 9)

  $badgeTextBrush = New-Object System.Drawing.SolidBrush($script:Color.Text)
  $badgeTextRect = New-Object System.Drawing.RectangleF(
    [float][Math]::Round($badgeX + 30), [float][Math]::Round($badgeY + 6), [float][Math]::Round($badgeW - 40), [float]$badgeLineH)
  $g.DrawString($BalanceText, $badgeFont, $badgeTextBrush, $badgeTextRect, $badgeFormat)

  if ($showStats) {
    $statsBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(242, 226, 233, 250))
    $statsRect = New-Object System.Drawing.RectangleF(
      [float][Math]::Round($badgeX + 6), [float][Math]::Round($badgeY + 6 + $badgeLineH + 2), [float][Math]::Round($badgeW - 12), [float]$statsLineH)
    $g.DrawString($script:State.StatsText, $script:FontStats, $statsBrush, $statsRect, $statsFormat)
    $statsBrush.Dispose()
  }

  $dotBrush.Dispose(); $badgeBrush.Dispose(); $badgePen.Dispose(); $badgePath.Dispose()
  $badgeTextBrush.Dispose()
  $badgeFormat.Dispose(); $statsFormat.Dispose()
  if ($ownsBadgeFont) { $badgeFont.Dispose() }
  $g.Dispose()
  return $bitmap
}

#endregion

if ($Preview) {
  $previewDir = Join-Path $script:Root 'preview'
  if (-not (Test-Path $previewDir)) { New-Item -ItemType Directory -Force -Path $previewDir | Out-Null }
  $shots = @(
    @{ Name = 'idle';    Args = @{ Expression = 'normal'; BalanceText = '¥8.47'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'blink';   Args = @{ Expression = 'blink'; BalanceText = '¥8.47'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'waiting'; Args = @{ Expression = 'waiting'; BalanceText = '¥8.47'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'talking'; Args = @{ Expression = 'happy'; Bubble = '余额还有 ¥8.47 哦～'; BalanceText = '¥8.47'; StatusColor = 'Ok'; Bob = -3 } },
    @{ Name = 'low';     Args = @{ Expression = 'sad'; Bubble = '余额只剩 ¥4.20 啦…'; BalanceText = '¥4.20'; StatusColor = 'Low'; Bob = 0 } },
    @{ Name = 'sleepy';  Args = @{ Expression = 'sleepy'; BalanceText = '¥8.47'; StatusColor = 'Ok'; Bob = 2 } },
    @{ Name = 'error';   Args = @{ Expression = 'sad'; Bubble = '查询失败：网络不可用'; BalanceText = '查询失败'; StatusColor = 'Error'; Bob = 0 } },
    @{ Name = 'stats';   Args = @{ Expression = 'normal'; BalanceText = '¥5.61'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'quota';   Args = @{ Expression = 'normal'; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'quota-single'; Args = @{ Expression = 'normal'; BalanceText = '额度 5h 100%｜周 100%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'quota-detail'; Args = @{ Expression = 'normal'; Bubble = 'ChatGPT Plus；5h 剩余 83%，10-14 20:48 重置；周 剩余 97%，10-21 15:48 重置'; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'query-1'; Args = @{ Expression = 'normal'; Bubble = '查询中.'; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'query-2'; Args = @{ Expression = 'normal'; Bubble = '查询中..'; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'query-3'; Args = @{ Expression = 'normal'; Bubble = '查询中...'; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'working-0'; Args = @{ Expression = 'working'; AnimationFrame = 0; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'working-1'; Args = @{ Expression = 'working'; AnimationFrame = 1; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'working-2'; Args = @{ Expression = 'working'; AnimationFrame = 2; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } },
    @{ Name = 'working-3'; Args = @{ Expression = 'working'; AnimationFrame = 3; BalanceText = '额度 5h 83%｜周 97%'; StatusColor = 'Ok'; Bob = 0 } }
  )
  $script:State = @{ ShowStats = $false; StatsText = '' }
  foreach ($shot in $shots) {
    $script:State.ShowStats = ($shot.Name -in @('stats', 'quota', 'quota-detail', 'query-1', 'query-2', 'query-3', 'working-0', 'working-1', 'working-2', 'working-3'))
    $script:State.StatsText = if ($shot.Name -eq 'stats') { '用量 58.8M｜缓存 99%｜12.3k tok/s｜¥1.5/h' } elseif ($script:State.ShowStats) { '用量 80k｜缓存 66%｜1.2k tok/s' } else { '' }
    $splat = $shot.Args
    $frame = New-PetFrame @splat
    $target = Join-Path $previewDir ($shot.Name + '.png')
    $frame.Save($target, [System.Drawing.Imaging.ImageFormat]::Png)
    $frame.Dispose()
    Write-Host "preview $target"
  }
  exit 0
}

#region 运行时状态

$script:State = @{
  Character       = 'fish'
  FishAction      = $null
  FishClickActions = @{}
  BailongLook     = 'dynamic'
  HajimiLook      = 'anime'
  HajimiIdle      = @{}
  HajimiAction    = $null
  SmartLooks      = $false
  BodyPercent     = 100
  BadgePercent    = 100
  NotifyRecovery  = $false
  AutoHideFullscreen = $false
  FullscreenHidden = $false
  FullscreenBypass = [IntPtr]::Zero
  FullscreenOwner = [IntPtr]::Zero
  UsageDetailOpen = $false
  Expression      = 'normal'
  ExpressionUntil = [datetime]::MinValue
  Bubble          = ''
  BubbleUntil     = [datetime]::MinValue
  BlinkUntil      = [datetime]::MinValue
  NextBlinkAt     = (Get-Date).AddSeconds(4)
  LastInteraction = Get-Date
  BalanceText     = '—'
  StatusColor     = 'Ok'
  LowBalance      = $false
  LastError       = $null
  AccountKind     = ''
  AccountSource   = ''
  Provider        = ''
  Model           = ''
  Currency        = $null
  BalanceValue    = $null
  AccountDetail   = ''
  AccountDetailCache = $null
  QuotaPlan       = ''
  QuotaWindows    = @()
  QuotaNotices    = $null
  QueriedAt       = $null
  HasAccountSnapshot = $false
  IsRefreshing    = $false
  ManualRefresh   = $false
  BalanceRefreshDue = $false
  SilentAccountRetry = $false
  QueryStartedAt  = [datetime]::MinValue
  TaskBusy        = $false
  TaskWaiting     = $false
  ActiveTasks     = 0
  TaskPhase       = 'unverified'
  WorkStartedAt   = [datetime]::UtcNow
  CompletionUntil = [datetime]::MinValue
  Bob             = 0
  BobPhase        = 0.0
  StatsText       = ''
  ShowStats       = $true
  NoActivate      = $true
  LastSignature   = ''
  WorkingFrameSignature = $null
  WorkingFrames   = [object[]]::new(4)
  BadgeBounds     = [System.Drawing.Rectangle]::Empty
  AccountDetailOpen = $false
}

$script:BaseX = 0
$script:BaseY = 0
$script:Bob = 0
$script:WatchdogMisses = 0
$script:AccountTask = $null
$script:PetScriptPath = $PSCommandPath
$script:PetProcessStartedAt = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
$script:PetStatusPath = Join-Path ([IO.Path]::GetTempPath()) 'balance-pet-status.json'
$script:PetStatusSignature = ''
$script:LastPetStatusAt = [datetime]::MinValue

function Get-BalanceDisplay {
  $alert = Get-AlertThreshold
  $config = Get-ProviderConfig
  $data = Get-LiveBalance -Config $config
  return ConvertTo-AccountDisplay -Query $data -Alert $alert
}

function Get-StatusText {
  $script:State.BalanceText
}

function Get-RenderedBubble {
  param([datetime]$Now = [datetime]::UtcNow)
  if ($script:State.AccountDetailOpen) { return Get-AccountDetailText -Now $Now }
  if ($script:State.IsRefreshing -and -not $script:State.SilentAccountRetry -and
      ($script:State.ManualRefresh -or -not $script:State.HasAccountSnapshot) -and
      (-not $script:State.Bubble -or $script:State.Bubble -like '查询失败：*')) {
    $elapsed = [Math]::Max(0, ($Now - $script:State.QueryStartedAt).TotalMilliseconds)
    $dots = 1 + ([int][Math]::Floor($elapsed / 400) % 3)
    return ('查询中' + ('.' * $dots))
  }
  if ($script:State.Bubble -and $script:State.Bubble.Contains('{b}')) {
    return $script:State.Bubble.Replace('{b}', $script:State.BalanceText)
  }
  return $script:State.Bubble
}

function Get-RenderedExpression {
  if ($script:State.Character -eq 'hajimi') { return Get-HajimiExpression }
  if ($script:State.FishAction) { return $script:State.FishAction.Expression }
  if ($script:State.TaskWaiting) { return 'waiting' }
  if ($script:State.TaskBusy -and $script:WorkingAtlas) { return 'working' }
  if (-not $script:State.TaskBusy -and [datetime]::UtcNow -lt $script:State.CompletionUntil) { return 'happy' }
  # Match New-PetFrame before comparing signatures, including the status file.
  if ($script:State.Expression -eq 'blink' -and -not $script:Sprites.ContainsKey('blink')) { return 'normal' }
  return $script:State.Expression
}

function Get-WorkingFrame {
  if ($script:State.Character -eq 'hajimi') { return 0 }
  if ($script:State.FishAction) { return $script:State.FishAction.Frame }
  if (-not $script:State.TaskBusy -or $script:State.TaskWaiting) { return 0 }
  $elapsed = [Math]::Max(0, ([datetime]::UtcNow - $script:State.WorkStartedAt).TotalMilliseconds)
  return ([int][Math]::Floor($elapsed / 160) % 4)
}

function Update-PetTaskActivity {
  $result = Update-TaskActivity
  $wasBusy = [bool]$script:State.TaskBusy
  $script:State.TaskBusy = [bool]$result.IsBusy
  $script:State.TaskWaiting = [bool]$result.WaitingForUser
  $script:State.ActiveTasks = [int]$result.ActiveCount
  $script:State.TaskPhase = $result.Phase
  if ($script:State.TaskBusy -and -not $wasBusy) {
    $script:State.WorkStartedAt = [datetime]::UtcNow
    if ($script:Dragon) { $script:Dragon.SmartUntil = 0L }
    $script:State.CompletionUntil = [datetime]::MinValue
  }
  if ($wasBusy -and -not $script:State.TaskBusy) {
    $script:State.Expression = if ($script:State.LowBalance) { 'sad' } else { 'normal' }
    $script:State.LastInteraction = Get-Date
  }
  if ($result.CompletedNow -and -not $script:State.TaskBusy) {
    $script:State.CompletionUntil = [datetime]::UtcNow.AddSeconds(2)
    if ($script:Dragon -and -not $script:State.FullscreenHidden) {
      if ($script:State.SmartLooks -and $script:BailongLooks.Contains('happy')) { Show-SmartLook -Id 'happy' }
      else { Start-BailongAction '18' -Automatic }
    }
  }
}

function Write-PetStatus {
  param([switch]$Force, [datetime]$Now = [datetime]::UtcNow)
  if ($script:PetPanel) { Update-PetPanel }
  try {
    $payload = [ordered]@{
      pid         = $PID
      script_path = $script:PetScriptPath
      process_started_at = $script:PetProcessStartedAt
      visible     = $script:Form.Visible -and -not $script:State.FullscreenHidden
      fullscreen_hidden = [bool]$script:State.FullscreenHidden
      auto_hide_fullscreen = [bool]$script:State.AutoHideFullscreen
      notify_recovery = [bool]$script:State.NotifyRecovery
      smart_looks = [bool]$script:State.SmartLooks
      body_percent = $script:State.BodyPercent
      badge_percent = $script:State.BadgePercent
      handle      = [int64]0
      location    = "$script:BaseX,$script:BaseY"
      expression  = Get-RenderedExpression
      character   = if ($script:State.Character) { $script:State.Character } else { 'fish' }
      hajimi_available = [bool]$script:HajimiLooks.Count
      hajimi_look = $script:State.HajimiLook
      hajimi_action = $script:State.HajimiAction.Id
      hajimi_idle = if ($script:State.HajimiIdle) { $script:State.HajimiIdle[$script:State.HajimiLook] }
      bailong_available = [bool]$script:BailongClips
      bailong_look = $script:State.BailongLook
      fish_action = $script:State.FishAction.Id
      fish_click_action = if ($script:LookFiles.Count) { Get-FishClickAction } else { 'default' }
      look        = if ($script:LookFiles.Count -gt 0) { [System.IO.Path]::GetFileNameWithoutExtension($script:LookFiles[$script:LookIndex]) } else { $null }
      lookCount   = $script:LookFiles.Count
      balance     = $script:State.BalanceText
      low         = $script:State.LowBalance
      bubble      = (Get-RenderedBubble) -replace '^查询中\.+$','查询中…'
      last_error  = $script:State.LastError
      account_kind = $script:State.AccountKind
      account_source = $script:State.AccountSource
      provider    = $script:State.Provider
      model       = $script:State.Model
      account_detail = $script:State.AccountDetail
      queried_at  = $script:State.QueriedAt
      refreshing  = [bool]$script:State.IsRefreshing
      show_stats  = [bool]$script:State.ShowStats
      no_activate = [bool]$script:State.NoActivate
      stats_text  = $script:State.StatsText
      token_requests = $script:Usage.Requests
      token_output = $script:Usage.Output
      task_busy   = [bool]$script:State.TaskBusy
      task_waiting_for_user = [bool]$script:State.TaskWaiting
      active_tasks = $script:State.ActiveTasks
      task_phase  = $script:State.TaskPhase
    }
    try { $payload.handle = $script:Form.Handle.ToInt64() } catch { }
    # Animation frames and the heartbeat timestamp do not count as changes.
    $signature = $payload | ConvertTo-Json -Compress
    if (-not $Force -and $signature -ceq $script:PetStatusSignature -and
        $Now -ge $script:LastPetStatusAt -and ($Now - $script:LastPetStatusAt).TotalSeconds -lt 15 -and
        [IO.File]::Exists($script:PetStatusPath)) { return }
    $payload.updated_at = $Now.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
    if ($script:Dragon) {
      $payload.animation_clip = $script:Dragon.Id
      $payload.animation_frame = $script:Dragon.Frame
    } else {
      $payload.animation_frame = Get-WorkingFrame
    }
    $pending = "$script:PetStatusPath.$PID.tmp"
    try {
      [IO.File]::WriteAllText($pending, ($payload | ConvertTo-Json -Compress))
      [IO.File]::Move($pending, $script:PetStatusPath, $true)
    } finally {
      if ([IO.File]::Exists($pending)) { [IO.File]::Delete($pending) }
    }
    $script:PetStatusSignature = $signature
    $script:LastPetStatusAt = $Now
  } catch { }
}

function Clear-WorkingFrameCache {
  $state = $script:State
  foreach ($frame in $state.WorkingFrames) {
    if ($frame) { $frame.Pixels.Dispose() }
  }
  [Array]::Clear($state.WorkingFrames, 0, $state.WorkingFrames.Length)
  $state.WorkingFrameSignature = $null
}

function Get-LayeredPetFrame {
  param([string]$Expression, [string]$Bubble, [int]$AnimationFrame, [string]$Context, [switch]$Force)
  $state = $script:State
  $working = $Expression -eq 'working'
  if ($state.WorkingFrameSignature -and ($Force -or -not $working -or $Context -cne $state.WorkingFrameSignature)) {
    Clear-WorkingFrameCache
  }
  if ($working) {
    $cached = $state.WorkingFrames[$AnimationFrame]
    if ($cached) { return $cached }
  }
  $badgeBounds = [System.Drawing.Rectangle]::Empty
  $bitmap = New-PetFrame -Expression $Expression -Bubble $Bubble -BalanceText $state.BalanceText `
    -StatusColor $state.StatusColor -AnimationFrame $AnimationFrame -BadgeBounds ([ref]$badgeBounds)
  try { $pixels = [PetLayer]::Prepare($bitmap) }
  finally { $bitmap.Dispose() }
  $frame = @{ Pixels = $pixels; BadgeBounds = $badgeBounds }
  if ($working) {
    $state.WorkingFrameSignature = $Context
    $state.WorkingFrames[$AnimationFrame] = $frame
  }
  return $frame
}

function Update-PetPace {
  $s = $script:State
  $ms = if ($s.FullscreenHidden) { 500 }
    elseif (-not $script:Dragon) { 120 }
    elseif ($script:Dragon.Mode -eq 'look' -and -not ($s.TaskBusy -or $s.TaskWaiting -or
        $script:Drag.Active -or $s.IsRefreshing -or $s.Bubble)) { 500 }
    else { 75 }
  if ($animTimer.Interval -ne $ms) { $animTimer.Interval = $ms }
}

function Sync-Frame {
  param([switch]$Force)
  $state = $script:State
  if ($state.FullscreenHidden) { return }
  if ($state.FishAction) { Update-FishAction }
  if ($state.HajimiAction -and [Environment]::TickCount64 -ge $state.HajimiAction.Until) { Stop-HajimiAction }
  $bubble = Get-RenderedBubble
  if ($script:Dragon) {
    try {
      $layer = Get-BailongLayer -Bubble $bubble -Force:$Force
      Update-PetPace
      if ($layer) { [PetLayer]::Push($script:Form.Handle, $layer, $script:BaseX, $script:BaseY) }
      return
    } catch {
      # Missing or damaged local artwork must never take down the quota monitor.
      Write-PetRuntimeLog -Event 'bailong-playback-error' -Details @{ clip=$script:Dragon.Id; exception_type=$_.Exception.GetType().Name }
      Close-BailongPlayer
      $state.Character = 'fish'
      $state.LastSignature = ''
      Update-CharacterMenu
      Show-Bubble -Text '白龙动画暂不可用，已切回大肥鱼' -Seconds 5
      $bubble = Get-RenderedBubble
    }
  }
  $expression = Get-RenderedExpression
  $animationFrame = Get-WorkingFrame
  $statsText = if ($state.ShowStats) { $state.StatsText } else { '' }
  $context = "$($state.Character)|$($state.HajimiLook)|$($state.HajimiAction.Id)|$expression|$($state.FishAction.Id)|$($state.TaskWaiting)|$($script:LookIndex)|$($state.BalanceText)|$($state.StatusColor)|$($state.IsRefreshing)|$statsText|$($state.ShowStats)|$bubble"
  $signature = "$animationFrame|$context"
  if (-not $Force -and $signature -ceq $state.LastSignature) { return }

  $frame = Get-LayeredPetFrame -Expression $expression -Bubble $bubble -AnimationFrame $animationFrame -Context $context -Force:$Force
  try { [PetLayer]::Push($script:Form.Handle, $frame.Pixels, $script:BaseX, ($script:BaseY + $script:Bob)) }
  finally { if ($expression -ne 'working') { $frame.Pixels.Dispose() } }
  $state.BadgeBounds = $frame.BadgeBounds
  $state.LastSignature = $signature
}

function Set-Bob {
  param([int]$Offset)
  if ($Offset -eq $script:Bob) { return }
  $script:Bob = $Offset
  [PetLayer]::MoveTo($script:Form.Handle, $script:BaseX, ($script:BaseY + $script:Bob))
}

function Show-Bubble {
  param([string]$Text, [double]$Seconds = 4.0, [string]$Expression, [switch]$AccountDetails)
  $script:State.Bubble = $Text
  $script:State.AccountDetailOpen = $AccountDetails.IsPresent
  $script:State.UsageDetailOpen = $false
  $script:State.BubbleUntil = (Get-Date).AddSeconds($Seconds)
  if ($Expression) {
    $script:State.Expression = $Expression
    $script:State.ExpressionUntil = (Get-Date).AddSeconds($Seconds)
  }
}

function Get-AccountDetailText {
  param([datetimeoffset]$Now = [datetimeoffset]::UtcNow)
  $state = $script:State
  $cached = $state.AccountDetailCache
  if ($cached -and $Now -ge $cached.CachedAt -and $Now -lt $cached.ValidUntil) { return $cached.Text }
  $validUntil = $Now.AddMinutes(1)
  $detail = if ($state.AccountDetail) { $state.AccountDetail } else { '暂无账户数据' }
  if ($state.QuotaWindows) {
    $lines = @($state.QuotaPlan)
    foreach ($window in $state.QuotaWindows) {
      $lines += "$($window.Label) 剩余 $($window.PercentText)"
      if (-not $window.ResetAt) {
        $lines += '重置时间未知'
        continue
      }
      $countdown = Format-QuotaResetCountdown -ResetAt $window.ResetAt -Now $Now
      $lines += "${countdown}（$($window.ResetLabel)）"
      $seconds = ($window.ResetAt - $Now).TotalSeconds
      if ($seconds -gt 0) {
        $untilChange = $seconds % 60
        if ($untilChange -eq 0) { $untilChange = 60 }
        $nextChange = $Now.AddSeconds($untilChange)
        if ($nextChange -lt $validUntil) { $validUntil = $nextChange }
      }
    }
    $detail = $lines -join "`n"
  }
  if ($state.QueriedAt) {
    try {
      $chinaZone = [TimeZoneInfo]::FindSystemTimeZoneById('China Standard Time')
      $updatedAt = [TimeZoneInfo]::ConvertTime([DateTimeOffset]$state.QueriedAt, $chinaZone)
      $detail += "`n上次成功更新 $($updatedAt.ToString('MM-dd HH:mm'))（北京时间）"
    } catch { }
  }
  if ($state.LastError) {
    $message = [string]$state.LastError
    if ($message.Length -gt 60) { $message = $message.Substring(0, 60) + '…' }
    $detail += "`n刷新失败：$message"
  }
  $state.AccountDetailCache = @{ CachedAt = $Now; ValidUntil = $validUntil; Text = $detail }
  return $detail
}

function Show-AccountDetails {
  if ($script:Dragon) { Start-BailongAction 'quota' }
  Show-Bubble -Text (Get-AccountDetailText) -Seconds 12 -AccountDetails
  Sync-Frame
}

function Show-LowQuotaNotice {
  param([datetimeoffset]$Now = [datetimeoffset]::UtcNow)
  $state = $script:State
  if (-not $state.QuotaWindows -or -not $state.AccountSource -or $state.LastError -or $state.IsRefreshing) { return }
  $noticeFile = Join-Path $script:DataDir 'quota-notices.json'
  if ($null -eq $state.QuotaNotices) {
    $state.QuotaNotices = @{}
    try {
      $saved = [IO.File]::ReadAllText($noticeFile) | ConvertFrom-Json -AsHashtable
      foreach ($key in $saved.Keys) {
        if ($key -cnotmatch '^[A-F0-9]{64}$') { continue }
        $entry = $saved[$key]
        # Old versions stored just the Unix reset time, or zero if unknown.
        if ($entry -isnot [Collections.IDictionary]) { $entry = @{ Reset=$entry; Phase='low' } }
        $reset = 0L
        if ($entry.Phase -in 'low','pending','done' -and [long]::TryParse([string]$entry.Reset, [ref]$reset) -and $reset -ge 0) {
          $state.QuotaNotices[$key] = @{ Reset=$reset; Phase=$entry.Phase }
        }
      }
    } catch { }
  }

  $notices = $state.QuotaNotices
  $changed = $false
  $low = @()
  $recoveries = [ordered]@{}
  $nowUnix = $Now.ToUnixTimeSeconds()
  $busy = $state.AccountDetailOpen -or $state.UsageDetailOpen -or $state.TaskWaiting -or $state.FullscreenHidden -or
    $script:Drag.Active -or ($state.Bubble -and $state.BubbleUntil -gt (Get-Date))
  foreach ($window in $state.QuotaWindows) {
    if ($null -eq $window.Percent -or ($window.ResetAt -and $window.ResetAt -le $Now)) { continue }
    $identity = $state.AccountSource + '|' + $window.Key
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($identity)))
    $entry = $notices[$key]
    if ($window.Percent -ge 10) {
      if (-not $entry) { continue }
      if ($entry.Phase -ne 'done') {
        $recoveries[$key] = "$($window.Label) $($window.PercentText)"
      } elseif ($entry.Reset -le $nowUnix) {
        [void]$notices.Remove($key)
        $changed = $true
      }
      continue
    }
    $reset = if ($window.ResetAt) { $window.ResetAt.ToUnixTimeSeconds() } else { 0L }
    if ($entry) {
      if ($entry.Reset -gt $nowUnix) { continue }
      if ($entry.Phase -eq 'low') {
        # A missing or late reset time alone does not confirm a new episode.
        if (-not $reset) { continue }
        if (-not $entry.Reset) { $entry.Reset = $reset; $changed = $true; continue }
      }
    }
    if ($busy) { continue }
    $low += "$($window.Label) $($window.PercentText)"
    $notices[$key] = @{ Reset=$reset; Phase='low' }
    $changed = $true
  }

  # Recheck any deferred recovery against the next successful reading. A new
  # low warning takes precedence, and a timer alone can never imply recovery.
  $smart = $script:Dragon -and $state.SmartLooks
  $defer = ($busy -or $low.Count) -and ($state.NotifyRecovery -or $smart)
  foreach ($key in $recoveries.Keys) {
    $entry = $notices[$key]
    if ($defer) {
      if ($entry.Phase -eq 'pending') { continue }
      $entry.Phase = 'pending'
    } elseif ($entry.Reset -gt $nowUnix) {
      $entry.Phase = 'done'
    } else {
      [void]$notices.Remove($key)
    }
    $changed = $true
  }
  if ($low.Count) {
    Show-Bubble -Text ('额度快用完了：' + ($low -join '｜')) -Seconds 6 -Expression 'sad'
  } elseif ($recoveries.Count -and -not $defer) {
    if ($state.NotifyRecovery) { Show-Bubble -Text ('额度已恢复 · ' + ($recoveries.Values -join '｜')) -Seconds 5 }
    if ($smart -and -not $state.LowBalance) { Show-SmartLook -Id 'star' }
  }
  if (-not $changed) { return }
  foreach ($entry in @($notices.GetEnumerator() | Sort-Object { $_.Value.Reset } | Select-Object -First ([Math]::Max(0, $notices.Count - 32)))) {
    [void]$notices.Remove([string]$entry.Key)
  }
  $pending = $noticeFile + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
  try {
    [void][IO.Directory]::CreateDirectory($script:DataDir)
    [IO.File]::WriteAllText($pending, ($notices | ConvertTo-Json -Compress))
    [IO.File]::Move($pending, $noticeFile, $true)
  } catch { } finally {
    try { [IO.File]::Delete($pending) } catch { }
  }
}

function Get-TalkLine {
  if ($script:State.LowBalance) {
    $line = $script:LowLines | Get-Random
  } else {
    $line = $script:Lines | Get-Random
  }
  # Keep the template until the frame is drawn, including after a manual refresh.
  return $line
}

function Clear-AccountSnapshot {
  $script:State.BalanceText = '—'
  $script:State.BalanceValue = $null
  $script:State.Currency = $null
  $script:State.LowBalance = $false
  $script:State.AccountDetail = ''
  $script:State.AccountDetailCache = $null
  $script:State.QuotaPlan = ''
  $script:State.QuotaWindows = @()
  if ($script:Dragon -and $script:Dragon.SmartId -in 'star','puff') { $script:Dragon.SmartUntil = 0L }
  if ($script:State.Bubble -like '额度快用完了：*' -or $script:State.Bubble -like '额度已恢复 · *' -or
      $script:State.Bubble -like '查询失败：*' -or
      $script:State.Bubble -like '*{b}*' -or $script:State.Bubble -in $script:LowLines) {
    $script:State.Bubble = ''
  }
  $script:State.QueriedAt = $null
  $script:State.HasAccountSnapshot = $false
  $script:State.LastError = $null
}

function Set-AccountQueryFailure {
  param([string]$Message)
  $firstFailure = -not $script:State.LastError
  if (-not $script:State.HasAccountSnapshot) { $script:State.BalanceText = '—' }
  $script:State.LastError = $Message
  $script:State.AccountDetailCache = $null
  $script:State.StatusColor = 'Error'
  if ($firstFailure) {
    $balanceTimer.Interval = $script:NormalRefreshMs
    if (-not $script:State.AccountDetailOpen) {
      if ($Message.Length -gt 40) { $Message = $Message.Substring(0, 40) + '…' }
      Show-Bubble -Text ('查询失败：' + $Message) -Seconds 6 -Expression 'sad'
    }
  } else {
    $limit = [Math]::Max($script:NormalRefreshMs, 300000)
    $balanceTimer.Interval = [int][Math]::Min([long]$limit, 2L * $balanceTimer.Interval)
  }
  $balanceTimer.Start()
}

function Update-Balance {
  param([switch]$Manual)
  # A manual refresh also satisfies any timer tick deferred during this drag.
  $script:State.BalanceRefreshDue = $false
  if ($script:AccountTask) {
    if ($Manual) { $script:State.SilentAccountRetry = $false; $script:State.ManualRefresh = $true }
    return
  }
  $balanceTimer.Stop()
  try {
    $script:AccountTask = Start-AccountClientQuery -Config (Get-ProviderConfig)
    $script:State.QueryStartedAt = [datetime]::UtcNow
    $script:State.IsRefreshing = $true
    $script:State.ManualRefresh = $Manual.IsPresent
    if ($animTimer -and $script:Dragon) { Update-PetPace }
    $script:State.SilentAccountRetry = -not $Manual -and [bool]$script:State.LastError
  } catch {
    Set-AccountQueryFailure -Message '无法识别当前账户，请检查查询模块'
  }
  Write-PetStatus
}

function Sync-AccountSource {
  param($Source)
  if ($script:State.AccountSource -and $script:State.AccountSource -cne $Source.source_id) {
    Clear-AccountSnapshot
    $script:State.SilentAccountRetry = $false
  }
  $script:State.AccountSource = $Source.source_id
  $script:State.AccountKind = $Source.kind
  $script:State.Provider = $Source.provider
  $script:State.Model = $Source.model
}

function Complete-BalanceQuery {
  $task = $script:AccountTask
  if (-not $task) { return }
  $succeeded = $false
  try {
    while ($message = Read-AccountClientMessage -Query $task) {
      if ($message.type -eq 'complete') { break }
      if ($task.Result) { throw '账户查询模块返回了多余结果' }
      if ($message.type -eq 'result') {
        $task.Result = $message.data
        continue
      }
      $source = $message.data
      if ($task.SourceId -or $source.source_id -isnot [string] -or -not $source.source_id -or
          $source.kind -cnotin @('quota', 'balance')) { throw '无法识别当前账户，请检查查询模块' }
      $task.SourceId = $source.source_id
      Sync-AccountSource -Source $source
      Write-PetStatus
    }
    if (-not $message) { return }
    $query = $task.Result
    if (-not $query -or ($message.ExitCode -ne 0 -and -not $query.error)) {
      throw '账户查询未完成，请检查服务商连接'
    }
    if ($query.error) {
      # The Node client rechecks the account before returning a result. An
      # error can identify the newer account, so clear any previous snapshot.
      if ($query.source_id -is [string] -and $query.source_id -and $query.kind -cin @('quota', 'balance')) {
        Sync-AccountSource -Source $query
      }
      throw [string]$query.error
    }
    if (-not $task.SourceId -or $query.source_id -cne $task.SourceId -or $query.kind -cne $script:State.AccountKind) {
      throw '无法验证查询结果的账户来源'
    }
    $display = ConvertTo-AccountDisplay -Query $query -Alert (Get-AlertThreshold)
    $script:State.BalanceText = $display.Text
    $script:State.BalanceValue = $display.Value
    $script:State.Currency = $display.Currency
    $script:State.AccountDetail = $display.Detail
    $script:State.AccountDetailCache = $null
    $script:State.QuotaPlan = $display.QuotaPlan
    $script:State.QuotaWindows = $display.QuotaWindows
    $script:State.QueriedAt = $display.QueriedAt
    $script:State.HasAccountSnapshot = $true
    if ($script:Dragon -and $display.Low -and -not $script:State.LowBalance -and
        -not ($script:State.TaskBusy -or $script:State.FullscreenHidden) -and
        -not ($script:State.SmartLooks -and $script:BailongLooks.Contains('puff'))) {
      Start-BailongAction '13' -Automatic
    }
    $script:State.LowBalance = $display.Low
    $script:State.StatusColor = if ($display.Low) { 'Low' } else { 'Ok' }
    $script:State.LastError = $null
    if ($display.Low -and -not $script:State.Bubble) {
      $script:State.Expression = 'sad'
    }
    if ($script:State.Bubble -like '查询失败：*') { $script:State.Bubble = '' }
    $balanceTimer.Interval = $script:NormalRefreshMs
    $balanceTimer.Start()
    $succeeded = $true
  } catch {
    Set-AccountQueryFailure -Message $_.Exception.Message
  }
  Close-AccountClientProcess -Process $task.Process
  $script:AccountTask = $null
  $script:State.IsRefreshing = $false
  if ($succeeded) {
    Show-LowQuotaNotice
    Write-BalanceLog
  }
  if ($script:State.ShowStats) { Update-StatsText }
  Write-PetStatus
}

function Save-PetPosition {
  $pending = "$script:StateFile.$PID.tmp"
  try {
    $prefs = [pscustomobject]@{
      x         = $script:BaseX
      y         = $script:BaseY
      look      = if ($script:LookFiles.Count -gt 0) { $script:LookFiles[$script:LookIndex] } else { $null }
      character = if ($script:State.Character -cin 'bailong','hajimi') { $script:State.Character } else { 'fish' }
      hajimiLook = if ($script:State.HajimiLook) { $script:State.HajimiLook } else { 'anime' }
      hajimiIdle = $script:State.HajimiIdle
      fishClickActions = $script:State.FishClickActions
      bailongLook = if ($script:State.BailongLook) { $script:State.BailongLook } else { 'dynamic' }
      stats     = [bool]$script:State.ShowStats
      noActivate = [bool]$script:State.NoActivate
      smartLooks = [bool]$script:State.SmartLooks
      bodyPercent = $script:State.BodyPercent
      badgePercent = $script:State.BadgePercent
      notifyRecovery = [bool]$script:State.NotifyRecovery
      autoHideFullscreen = [bool]$script:State.AutoHideFullscreen
      updatedAt = (Get-Date).ToString('s')
    }
    [IO.File]::WriteAllText($pending, ($prefs | ConvertTo-Json))
    [IO.File]::Move($pending, $script:StateFile, $true)
  } catch {
    try { [IO.File]::Delete($pending) } catch { }
  }
}

function Get-SavedState {
  try {
    if (Test-Path -LiteralPath $script:StateFile) {
      $saved = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json
      if ($null -ne $saved.x -and $null -ne $saved.y) {
        $showSavedStats = if ($null -ne $saved.stats) { [bool]$saved.stats } else { $true }
        $savedNoActivate = if ($saved.noActivate -is [bool]) { $saved.noActivate } else { $true }
        $character = if ($saved.character -is [string] -and $saved.character -cin 'bailong','hajimi') { $saved.character } else { 'fish' }
        $hajimiIdle = @{}
        foreach ($skin in 'jimiq','jimistd') {
          $pose = $saved.hajimiIdle.$skin
          if ($pose -is [string] -and $script:JimiPoses -and $script:JimiPoses[$skin] -and $script:JimiPoses[$skin].Contains($pose)) {
            $hajimiIdle[$skin] = $pose
          }
        }
        $dragonLook = if ($saved.bailongLook -is [string] -and $saved.bailongLook -cin 'happy','daze','puff','star') { $saved.bailongLook } else { 'dynamic' }
        return @{ X = [int]$saved.x; Y = [int]$saved.y; Look = $saved.look; Character = $character
          HajimiLook = if ($saved.hajimiLook -is [string] -and $script:HajimiNames -and $script:HajimiNames.Contains($saved.hajimiLook)) { $saved.hajimiLook } else { 'anime' }
          HajimiIdle = $hajimiIdle
          BailongLook = $dragonLook; Stats = $showSavedStats; NoActivate = $savedNoActivate
          FishClickActions = $saved.fishClickActions
          SmartLooks = ($saved.smartLooks -is [bool] -and $saved.smartLooks)
          AutoHideFullscreen = ($saved.autoHideFullscreen -is [bool] -and $saved.autoHideFullscreen)
          NotifyRecovery = ($saved.notifyRecovery -is [bool] -and $saved.notifyRecovery)
          BodyPercent = if ($saved.bodyPercent -in 70,85,100,120) { [int]$saved.bodyPercent } else { 100 }
          BadgePercent = if ($saved.badgePercent -in 70,85,100,120) { [int]$saved.badgePercent } else { 100 }
        }
      }
    }
  } catch { }
  return $null
}

#endregion

#region 交互与主循环

Add-Type -AssemblyName System.Windows.Forms
. (Join-Path $PSScriptRoot 'window-interaction.ps1')
. (Join-Path $PSScriptRoot 'panel-art.ps1')
. (Join-Path $PSScriptRoot 'pet-panel.ps1')
[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::ThrowException)
try { [System.Windows.Forms.Application]::SetHighDpiMode([System.Windows.Forms.HighDpiMode]::PerMonitorV2) } catch { }

$form = New-Object BalancePetForm
$form.Text = '余额桌宠'
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.MinimizeBox = $false
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::Black
$script:Form = $form

function Set-PetSize {
  $layout = Get-PetLayout $script:State.BodyPercent $script:State.BadgePercent
  $size = [Drawing.Size]::new($layout.Width, $layout.Height)
  $script:Layout = $layout
  if (-not $script:PetSize) {
    $script:PetSize = $size
    $script:Form.ClientSize = $size
    return
  }
  # Keep the bottom centre stationary. UpdateLayeredWindow applies the new bounds in one operation.
  $script:BaseX += [int](($script:PetSize.Width - $size.Width) / 2)
  $script:BaseY += $script:PetSize.Height - $size.Height
  $script:PetSize = $size
  Clear-WorkingFrameCache
  Sync-Frame -Force
  Move-PetToCorner -OnlyIfOffscreen
  Save-PetPosition
  Write-PetStatus -Force
}

function Move-PetToCorner {
  param([switch]$OnlyIfOffscreen)
  if ($OnlyIfOffscreen) {
    $rect = [Drawing.Rectangle]::new($script:BaseX, ($script:BaseY + $script:Bob), $script:PetSize.Width, $script:PetSize.Height)
    $screens = [System.Windows.Forms.Screen]::AllScreens
    if (Test-PetOnScreen -VisibleBounds $rect -ScreenBounds @($screens.WorkingArea) -CheckPixels) { return }
    $screen = [System.Windows.Forms.Screen]::FromRectangle($rect)
  } else {
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen
  }
  if (-not $screen) { return }
  $corner = Get-PetCornerPosition -WorkArea $screen.WorkingArea -Size $script:PetSize
  $script:BaseX = $corner.X
  $script:BaseY = $corner.Y
  if ($script:Form.IsHandleCreated) {
    [PetLayer]::MoveTo($script:Form.Handle, $script:BaseX, ($script:BaseY + $script:Bob))
  }
  Save-PetPosition
}

$script:BailongClips = Get-BailongLibrary
$script:BailongLooks = Get-BailongLooks
$script:HajimiLooks = Get-HajimiLooks
$saved = Get-SavedState
if ($script:HajimiLooks.Count) {
  $script:State.HajimiLook = if ($saved.HajimiLook -and $script:HajimiLooks.Contains($saved.HajimiLook)) {
    $saved.HajimiLook
  } else { @($script:HajimiLooks.Keys)[0] }
}
if ($saved) {
  foreach ($key in 'BodyPercent','BadgePercent','SmartLooks','NotifyRecovery','AutoHideFullscreen') {
    $script:State[$key] = $saved[$key]
  }
}
Set-PetSize
if ($saved) {
  $script:State.HajimiIdle = $saved.HajimiIdle
  Restore-FishClickActions $saved.FishClickActions
  if ($script:BailongLooks.Contains($saved.BailongLook)) { $script:State.BailongLook = $saved.BailongLook }
  if ($saved.Character -eq 'bailong' -and $script:BailongClips) {
    $script:Dragon = New-BailongPlayer
    Set-BailongLook -Id $script:State.BailongLook
    $script:State.Character = 'bailong'
  } elseif ($saved.Character -eq 'hajimi' -and $script:HajimiLooks.Count) {
    try {
      $null = Get-HajimiSprite $script:State.HajimiLook 'sit'
      $script:State.Character = 'hajimi'
    } catch { Write-PetRuntimeLog -Event 'hajimi-look-error' }
  }
  if ($saved.Look) { $null = Set-Look -File $saved.Look }
  $script:State.ShowStats = [bool]$saved.Stats
  $script:State.NoActivate = [bool]$saved.NoActivate
  $script:BaseX = $saved.X
  $script:BaseY = $saved.Y
  Move-PetToCorner -OnlyIfOffscreen
} else {
  Move-PetToCorner
}
$form.NoActivate = [bool]$script:State.NoActivate
$form.Location = New-Object System.Drawing.Point($script:BaseX, $script:BaseY)

# 拖动
$script:Drag = @{ Active = $false }

function Update-PetDrag {
  param([System.Drawing.Point]$Location)
  $drag = $script:Drag
  # Measure from mouse-down in screen coordinates. Neither small steps nor
  # the window's breathing offset can move the origin of this gesture.
  $point = $script:Form.PointToScreen($Location)
  $dx = $point.X - $drag.Start.X
  $dy = $point.Y - $drag.Start.Y
  if (-not $drag.Moved -and [Math]::Abs($dx) -le 2 -and [Math]::Abs($dy) -le 2) { return }
  $drag.Moved = $true
  $newX = $drag.BaseX + $dx
  $newY = $drag.BaseY + $dy
  if ($newX -eq $script:BaseX -and $newY -eq $script:BaseY) { return }
  $script:BaseX = $newX
  $script:BaseY = $newY
  [PetLayer]::MoveTo($script:Form.Handle, $script:BaseX, ($script:BaseY + $script:Bob))
}

function Complete-PetDrag {
  param($ReleasePoint)
  $drag = $script:Drag
  if (-not $drag.Active) { return }
  $drag.Active = $false
  if ($null -ne $ReleasePoint) { Update-PetDrag -Location $ReleasePoint }
  if ($script:Form.Capture) { $script:Form.Capture = $false }
  $script:State.LastInteraction = Get-Date
  if ($drag.Moved) {
    if ($script:Dragon) { Start-BailongAction 'landing' }
    if ($script:State.Character -eq 'hajimi') { Sync-Frame }
    Move-PetToCorner -OnlyIfOffscreen
    Save-PetPosition
    Write-PetStatus
  } elseif ($null -ne $ReleasePoint) {
    # A cancelled capture has no release point and cannot synthesize a click.
    if ($script:State.BadgeBounds.Contains($drag.Offset) -and $script:State.BadgeBounds.Contains($ReleasePoint)) {
      Show-AccountDetails
    } else {
      if ($script:Dragon) {
        $action = '01','04','05','08','09','17','20','24','25' | Where-Object { $_ -ne $script:Dragon.Id } | Get-Random
        Start-BailongAction $action -Talk
      } elseif ($script:State.Character -eq 'hajimi') {
        $poses = Get-JimiPoses $script:State.HajimiLook
        $options = if ($poses) { 'pat','react','proud','float' | Where-Object { $poses.Contains($_) } }
                   else { 'happy','hug','reach','panic' }
        $action = $options | Where-Object { $_ -ne $script:State.HajimiAction.Id } | Get-Random
        if ($action) { Start-HajimiAction $action }
      } else {
        $action = Get-FishClickAction
        if ($action -eq 'default') {
          Stop-FishAction
          if (-not (Test-PetBubbleProtected)) {
            Show-Bubble -Text (Get-TalkLine) -Seconds 4 -Expression $(if ($script:State.LowBalance) { 'sad' } else { 'happy' })
          }
        } else { Start-FishAction -Id $action }
      }
      Update-Balance -Manual
      Sync-Frame
    }
  }
  if ($script:State.BalanceRefreshDue) { Update-Balance }
}

$form.Add_MouseDown({
  param($sender, $event)
  if ($event.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
  if ($script:Drag.Active) { Complete-PetDrag }
  $script:Drag = @{
    Active = $true; Moved = $false; Offset = $event.Location
    Start = $sender.PointToScreen($event.Location)
    BaseX = $script:BaseX; BaseY = $script:BaseY
  }
  $sender.Capture = $true
  if ($script:Dragon) { Update-PetPace }
})

$form.Add_MouseMove({
  param($sender, $event)
  if (-not $script:Drag.Active) { return }
  if (-not $sender.Capture -or -not ($event.Button -band [System.Windows.Forms.MouseButtons]::Left)) {
    Complete-PetDrag
    return
  }
  Update-PetDrag -Location $event.Location
})

$form.Add_MouseUp({
  param($sender, $event)
  if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
    Complete-PetDrag -ReleasePoint $event.Location
  }
})

# Reuse the task tick. Only check the foreground client on the character's monitor.
function Set-PetFullscreen {
  param([IntPtr]$Owner)
  $s = $script:State
  if (-not $s.AutoHideFullscreen) { $Owner = [IntPtr]::Zero }
  if ($Owner -ne $s.FullscreenBypass) { $s.FullscreenBypass = [IntPtr]::Zero }
  $s.FullscreenOwner = $Owner
  $hide = $Owner -ne [IntPtr]::Zero -and $Owner -ne $s.FullscreenBypass
  if ($s.FullscreenHidden -eq $hide) { return }
  if ($hide) {
    if ($script:PetPanel) { Close-PetPanel }
    if (-not $script:RestoreIcon) {
      $script:RestoreIcon = [Windows.Forms.NotifyIcon]::new()
      $script:RestoreIcon.Icon = [Drawing.SystemIcons]::Application
      $script:RestoreIcon.Text = '桌宠已随全屏隐藏，单击恢复'
      $script:RestoreIcon.Add_Click({
        $script:State.FullscreenBypass = $script:State.FullscreenOwner
        Set-PetFullscreen -Owner $script:State.FullscreenOwner
      })
    }
    $script:RestoreIcon.Visible = $true
    $script:Form.Hide()
    $s.FullscreenHidden = $true
  } else {
    $s.FullscreenHidden = $false
    Sync-Frame -Force
    $script:Form.RestorePet()
    $script:RestoreIcon.Visible = $false
  }
  Update-PetPace
  Write-PetStatus -Force
}

function Update-PetFullscreen {
  if ($script:Drag.Active -or $menu.Visible) { return }
  $center = [Drawing.Point]::new(($script:BaseX + $script:PetSize.Width / 2),
    ($script:BaseY + 164 + $script:Layout.Side / 2))
  $monitor = [Windows.Forms.Screen]::FromPoint($center)
  Set-PetFullscreen -Owner ([BalancePetForm]::FullscreenWindow($script:Form.Handle, $monitor.Bounds))
}

# 右键菜单
function Update-CharacterMenu {
  $dragonActive = [bool]$script:Dragon
  $hajimiActive = $script:State.Character -eq 'hajimi'
  $fishActive = -not ($hajimiActive -or $dragonActive)
  $itemFish.Checked = $fishActive
  $itemHajimi.Checked = $hajimiActive
  $itemHajimiLook.Available = $hajimiActive
  $itemHajimiActions.Available = $hajimiActive
  if ($hajimiActive) { Update-HajimiActionMenu $itemHajimiActions }
  foreach ($option in $itemHajimiLook.DropDownItems) { $option.Checked = $option.Tag -eq $script:State.HajimiLook }
  $itemDragon.Checked = $dragonActive
  $itemDragon.Enabled = [bool]$script:BailongClips
  $itemLook.Available = $fishActive
  $itemFishActions.Available = $fishActive
  $itemBailongLook.Available = $dragonActive -and $script:BailongLooks.Count -gt 0
  foreach ($item in $itemBailongLook.DropDownItems) {
    if ($item.Tag) { $item.Checked = $item.Tag -eq $script:State.BailongLook }
  }
  $itemSmartLooks.Checked = $script:State.SmartLooks
  $itemActions.Available = $dragonActive
  if ($animTimer) { Update-PetPace }
}

function Set-PetCharacter {
  param([ValidateSet('fish','bailong','hajimi')][string]$Character)
  if ($script:State.Character -eq $Character) { return }
  if ($Character -eq 'bailong' -and -not $script:BailongClips) { return }
  if ($Character -eq 'hajimi') {
    if (-not $script:HajimiLooks.Count) { return }
    try { $null = Get-HajimiSprite $script:State.HajimiLook 'sit' }
    catch {
      if (-not (Test-PetBubbleProtected)) { Show-Bubble -Text '哈基米立绘暂不可用，请检查素材' -Seconds 4 }
      Sync-Frame
      return
    }
  }
  Stop-FishAction
  if ($script:State.Character -eq 'hajimi') { Close-HajimiPlayer }
  Close-BailongPlayer
  Clear-WorkingFrameCache
  $script:State.Character = $Character
  $script:State.LastSignature = ''
  $script:State.Expression = if ($script:State.LowBalance) { 'sad' } else { 'normal' }
  $script:Bob = 0
  if ($Character -eq 'bailong') {
    $script:Dragon = New-BailongPlayer
    Set-BailongLook -Id $script:State.BailongLook
    Start-BailongAction '01'
  } elseif ($Character -eq 'hajimi' -and $script:State.TaskBusy) {
    $script:State.HajimiAction = @{ Id='preview'; Until=[Environment]::TickCount64+3000 }
  }
  # Keep account and usage details intact when swapping the artwork.
  if (-not (Test-PetBubbleProtected)) {
    $script:State.Bubble = ''
  }
  Update-CharacterMenu
  Sync-Frame -Force
  Save-PetPosition
  Write-PetStatus -Force
}

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$itemPanel = $menu.Items.Add('桌宠面板')
$itemPanel.Add_Click({ Show-PetPanel })
[void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
$itemRefresh = $menu.Items.Add('立即刷新余额')
$itemTalk = $menu.Items.Add('打个招呼')
$itemCharacter = $menu.Items.Add('桌宠角色')
$itemFish = $itemCharacter.DropDownItems.Add('大肥鱼')
$itemDragon = $itemCharacter.DropDownItems.Add('白龙')
$itemFish.Add_Click({ Set-PetCharacter 'fish' })
$itemDragon.Add_Click({ Set-PetCharacter 'bailong' })
$itemHajimi = $itemCharacter.DropDownItems.Add('哈基米')
$itemHajimi.Add_Click({ Set-PetCharacter 'hajimi' })
$itemHajimi.Available = $script:HajimiLooks.Count -gt 0
$itemDragon.Available = [bool]$script:BailongClips
$itemCharacter.Available = [bool]$script:BailongClips -or $itemHajimi.Available
$itemLook = $menu.Items.Add('大肥鱼形象')
$itemFishActions = $menu.Items.Add('大肥鱼动作')
Initialize-FishMenus -Looks $itemLook -Actions $itemFishActions
$itemBailongLook = $menu.Items.Add('白龙形象')
foreach ($id in @('dynamic') + @($script:BailongLooks.Keys)) {
  $name = if ($id -eq 'dynamic') { '原版动态' } else { $script:BailongLooks[$id].Name }
  $option = $itemBailongLook.DropDownItems.Add($name)
  $option.Tag = $id
  $option.Add_Click({
    param($sender, $event)
    $script:State.SmartLooks = $false
    $script:Dragon.SmartCache.Clear()
    $script:Dragon.SmartUntil = 0L
    Set-BailongLook -Id $sender.Tag -Preview
    if ($script:State.BailongLook -ne $sender.Tag) {
      Show-Bubble -Text '这张形象暂不可用，已恢复白龙原版动态' -Seconds 4
    }
    Update-CharacterMenu
    Sync-Frame -Force
    Save-PetPosition
    Write-PetStatus -Force
  })
}
[void]$itemBailongLook.DropDownItems.Add([Windows.Forms.ToolStripSeparator]::new())
$itemSmartLooks = $itemBailongLook.DropDownItems.Add('智能表情')
$itemSmartLooks.CheckOnClick = $true
$itemSmartLooks.Add_Click({
  $script:State.SmartLooks = $itemSmartLooks.Checked
  $script:Dragon.SmartUntil = 0L
  if (-not $script:State.SmartLooks) { $script:Dragon.SmartCache.Clear() }
  Sync-Frame -Force
  Save-PetPosition
  Write-PetStatus -Force
})
$itemActions = $menu.Items.Add('白龙动作')
if ($script:BailongClips) {
  $groups = @{
    interact = $itemActions.DropDownItems.Add('互动')
    idle = $itemActions.DropDownItems.Add('待机')
    work = $itemActions.DropDownItems.Add('工作')
  }
  foreach ($id in $script:BailongClips.Keys) {
    if ($id -in 'drag','landing','quota') { continue }
    $group = if ($id -like 'idle*') { 'idle' } elseif ($id -like 'work*') { 'work' } else { 'interact' }
    $actionItem = $groups[$group].DropDownItems.Add($script:BailongClips[$id].Name)
    $actionItem.Tag = $id
    $actionItem.Add_Click({
      param($sender, $event)
      Start-BailongAction $sender.Tag -Talk
      Sync-Frame
    })
  }
}
$itemHajimiLook = $menu.Items.Add('哈基米形象')
$itemHajimiActions = $menu.Items.Add('哈基米动作')
Initialize-HajimiMenus $itemHajimiLook $itemHajimiActions
$itemStats = $menu.Items.Add('显示用量信息')
$itemStats.CheckOnClick = $true
$itemStats.Checked = [bool]$script:State.ShowStats
$itemNoActivate = $menu.Items.Add('不抢焦点')
$itemNoActivate.CheckOnClick = $true
$itemNoActivate.Checked = [bool]$script:State.NoActivate
$itemSettings = $menu.Items.Add('桌宠设置')
$sizeMenus = [ordered]@{ BodyPercent='角色大小'; BadgePercent='额度牌大小' }
foreach ($key in $sizeMenus.Keys) {
  $sizes = $itemSettings.DropDownItems.Add($sizeMenus[$key])
  $sizes.Tag = $key
  foreach ($percent in 70,85,100,120) {
    $sizeItem = $sizes.DropDownItems.Add("$percent%")
    $sizeItem.Tag = $percent
    $sizeItem.Checked = $script:State[$key] -eq $percent
    $sizeItem.Add_Click({
      param($sender, $event)
      $parent = $sender.OwnerItem
      if ($script:State[$parent.Tag] -eq $sender.Tag) { return }
      $script:State[$parent.Tag] = $sender.Tag
      foreach ($option in $parent.DropDownItems) { $option.Checked = $option -eq $sender }
      Set-PetSize
    })
  }
}
$itemFullscreen = $itemSettings.DropDownItems.Add('全屏自动隐藏')
$itemFullscreen.CheckOnClick = $true
$itemFullscreen.Checked = $script:State.AutoHideFullscreen
$itemFullscreen.Add_Click({
  $script:State.AutoHideFullscreen = $itemFullscreen.Checked
  $script:State.FullscreenBypass = [IntPtr]::Zero
  Save-PetPosition
  Write-PetStatus -Force
})
$itemRecovery = $itemSettings.DropDownItems.Add('额度恢复提醒')
$itemRecovery.CheckOnClick = $true
$itemRecovery.Checked = $script:State.NotifyRecovery
$itemRecovery.Add_Click({
  $script:State.NotifyRecovery = $itemRecovery.Checked
  Save-PetPosition
  Write-PetStatus -Force
})
$itemUsage = $menu.Items.Add('用量详情')
$itemAccount = $menu.Items.Add('账户余额 / 额度详情')
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$itemReset = $menu.Items.Add('回到右下角')
$itemExit = $menu.Items.Add('退出')

$itemRefresh.Add_Click({
  if ($script:Dragon) { Start-BailongAction 'quota' }
  Update-Balance -Manual
  Sync-Frame
})
$itemAccount.Add_Click({ Show-AccountDetails })
$itemTalk.Add_Click({
  $script:State.LastInteraction = Get-Date
  if ($script:Dragon) { Start-BailongAction '01' -Talk }
  elseif ($script:State.Character -eq 'hajimi') {
    if (Get-JimiPoses $script:State.HajimiLook) { Start-HajimiAction 'greet' }
    else { Start-HajimiAction 'happy' }
  }
  elseif (-not (Test-PetBubbleProtected)) { Stop-FishAction; Show-Bubble -Text (Get-TalkLine) -Seconds 4 -Expression 'happy' }
  Sync-Frame
})
$itemStats.Add_Click({
  $script:State.ShowStats = [bool]$itemStats.Checked
  if ($script:State.ShowStats) {
    Update-PetUsage
    Update-StatsText
  }
  Save-PetPosition
  Sync-Frame -Force
  Write-PetStatus
})
$itemUsage.Add_Click({
  $script:State.LastInteraction = Get-Date
  Update-PetUsage
  Show-Bubble -Text (Get-UsageDetail) -Seconds 12
  $script:State.UsageDetailOpen = $true
  Sync-Frame -Force
})
$itemNoActivate.Add_Click({
  $script:Form.NoActivate = [bool]$itemNoActivate.Checked
  $script:State.NoActivate = [bool]$itemNoActivate.Checked
  Save-PetPosition
  Write-PetStatus
})
$itemReset.Add_Click({ Move-PetToCorner })
$itemExit.Add_Click({ $script:CloseCause = 'menu-exit'; $script:Form.Close() })
Connect-PetContextMenu -Form $form -Menu $menu

# 动画与状态推进
$animTimer = New-Object System.Windows.Forms.Timer
Update-CharacterMenu
$animTimer.Add_Tick({
  # Recover lost capture even if MouseUp never arrives. Waiting for a timer
  # tick also lets a normal WinForms release finish dispatching its MouseUp.
  if ($script:Drag.Active -and -not $script:Form.Capture) { Complete-PetDrag }
  Complete-BalanceQuery
  $now = Get-Date
  $state = $script:State

  # 台词到期
  if ($now -gt $state.BubbleUntil) {
    $state.Bubble = ''
    $state.AccountDetailOpen = $false
    $state.UsageDetailOpen = $false
  }

  if ($state.FullscreenHidden) { return }

  # 表情到期回落
  if ($state.Expression -in @('happy', 'sad', 'blink') -and $now -gt $state.ExpressionUntil -and $now -gt $state.BlinkUntil) {
    if ($state.LowBalance) { $state.Expression = 'sad' } else { $state.Expression = 'normal' }
  }

  # 白龙的原生动画已经包含眨眼和呼吸。
  if ($script:Dragon) {
    Sync-Frame
    return
  }

  # 眨眼
  if ($state.Expression -eq 'normal' -and $now -gt $state.NextBlinkAt) {
    $state.Expression = 'blink'
    $state.BlinkUntil = $now.AddMilliseconds(140)
    $state.NextBlinkAt = $now.AddSeconds((Get-Random -Minimum 3 -Maximum 7))
  }
  if ($state.Expression -eq 'blink' -and $now -gt $state.BlinkUntil) { $state.Expression = 'normal' }

  # 无任务时保持所选常态；任务动画与鼠标闲置时间无关。
  if (-not $state.TaskBusy -and $state.Expression -eq 'sleepy') { $state.Expression = 'normal' }

  # 呼吸浮动
  if ($state.Expression -eq 'sleepy') {
    Set-Bob -Offset ([int][Math]::Round([Math]::Sin($state.BobPhase) * 2))
  } else {
    Set-Bob -Offset ([int][Math]::Round([Math]::Sin($state.BobPhase) * 3))
  }
  $state.BobPhase += 0.18

  Sync-Frame
})

# 余额刷新
$balanceTimer = New-Object System.Windows.Forms.Timer
$script:NormalRefreshMs = [int][Math]::Min([long][int]::MaxValue, 1000L * [Math]::Max(5, $RefreshSeconds))
$balanceTimer.Interval = $script:NormalRefreshMs
$balanceTimer.Add_Tick({
  if ($script:Drag.Active) {
    $balanceTimer.Stop()
    $script:State.BalanceRefreshDue = $true
    return
  }
  Update-Balance
})

# 随 Codex 关闭：找不到 Codex 进程连续 15 秒就自己退出
$watchdogTimer = New-Object System.Windows.Forms.Timer
$watchdogTimer.Interval = 5000
$watchdogTimer.Add_Tick({
  if (Test-CodexRunning) {
    if ($script:WatchdogMisses -gt 0) {
      Write-PetRuntimeLog -Event 'watchdog-recovered' -Details @{ previous_misses = $script:WatchdogMisses }
    }
    $script:WatchdogMisses = 0
    return
  }
  $script:WatchdogMisses++
  Write-PetRuntimeLog -Event 'watchdog-miss' -Details @{ misses = $script:WatchdogMisses }
  if ($script:WatchdogMisses -ge 3) {
    $script:CloseCause = 'codex-not-running'
    Write-Host 'codex 已退出，桌宠随之关闭'
    $script:Form.Close()
  }
})

function Update-PetUsage {
  Update-UsageStats -RolloutFiles $script:TaskActivity.RolloutFiles -MaxBytes 131072 -BudgetMs 8
  if ($script:Usage.Backlog) { $historyTimer.Start() }
}

# Defer the first session scan until the window has a frame. Subsequent ticks
# only drain the existing snapshot, without a directory or database poll.
$script:FirstHistoryRead = $true
$historyTimer = New-Object System.Windows.Forms.Timer
$historyTimer.Interval = 30
$historyTimer.Add_Tick({
  if ($script:Drag.Active) { return }
  if ($script:FirstHistoryRead) {
    $script:FirstHistoryRead = $false
    Update-PetTaskActivity
    Update-PetUsage
    if ($script:State.ShowStats) { Update-StatsText }
    Sync-Frame
    Write-PetStatus
  } else {
    if ($script:TaskActivity.PendingReads.Count) { Invoke-TaskReadSlice }
    if ($script:Usage.Backlog) {
      Continue-UsageRead -MaxBytes 131072
      if (-not $script:Usage.Backlog) {
        if ($script:State.ShowStats) { Update-StatsText }
        if ($script:State.UsageDetailOpen) { $script:State.Bubble = Get-UsageDetail }
        Sync-Frame
      }
    }
  }
  if (-not $script:TaskActivity.PendingReads.Count -and -not $script:Usage.Backlog) { $historyTimer.Stop() }
})

# 用量统计：每 5 秒增量读一次会话记录，只在开启显示时重绘
$statsTimer = New-Object System.Windows.Forms.Timer
$statsTimer.Interval = 5000
$statsTimer.Add_Tick({
  Update-PetUsage
  if ($script:State.ShowStats) { Update-StatsText }
  if ($script:State.UsageDetailOpen) { $script:State.Bubble = Get-UsageDetail }
  if ($script:State.ShowStats -or $script:State.UsageDetailOpen) { Sync-Frame }
})

$taskTimer = New-Object System.Windows.Forms.Timer
$taskTimer.Interval = 2000
$taskTimer.Add_Tick({
  if (-not $script:Drag.Active) { Move-PetToCorner -OnlyIfOffscreen }
  if ($script:State.AutoHideFullscreen -or $script:State.FullscreenHidden) { Update-PetFullscreen }
  Update-PetTaskActivity
  if ($script:TaskActivity.PendingReads.Count) { $historyTimer.Start() }
  Sync-Frame
  Write-PetStatus
})

$form.Add_Shown({
  Write-PetRuntimeLog -Event 'window-shown'
  [PetLayer]::MakeLayered($script:Form.Handle)
  Update-Balance
  if ($script:State.ShowStats) { Update-StatsText }
  $script:State.Expression = if ($script:State.LowBalance) { 'sad' } else { 'normal' }
  Sync-Frame -Force
  if ($script:PetSize) { Move-PetToCorner -OnlyIfOffscreen }
  if ($script:State.AutoHideFullscreen) { Update-PetFullscreen }
  Write-PetStatus -Force
  $animTimer.Start()
  $historyTimer.Start()
  $statsTimer.Start()
  $taskTimer.Start()
  if (-not $DisableWatchdog) { $watchdogTimer.Start() }
})

$form.Add_FormClosed({
  param($sender, $event)
  Write-PetRuntimeLog -Event 'window-closed' -Details @{ cause = $script:CloseCause; reason = [string]$event.CloseReason }
  $historyTimer.Stop()
  $animTimer.Stop(); $balanceTimer.Stop(); $statsTimer.Stop(); $watchdogTimer.Stop(); $taskTimer.Stop()
  if ($script:AccountTask) { Close-AccountClientProcess -Process $script:AccountTask.Process }
  if ($script:PetPanel) { Close-PetPanel }
  if ($script:RestoreIcon) { $script:RestoreIcon.Dispose() }
  Write-BalanceLog -Force
  Save-PetPosition
  Clear-WorkingFrameCache
  Close-BailongPlayer
  Close-HajimiPlayer
  foreach ($item in $itemLook.DropDownItems) { if ($item.Image) { $item.Image.Dispose() } }
  foreach ($sprite in $script:Sprites.Values) { $sprite.Dispose() }
  if ($script:WorkingAtlas) { $script:WorkingAtlas.Dispose() }
  if ($script:TaskActivity.StoreProcess) {
    try { if (-not $script:TaskActivity.StoreProcess.HasExited) { $script:TaskActivity.StoreProcess.Kill() }; $script:TaskActivity.StoreProcess.Dispose() } catch { }
  }
})

[System.Windows.Forms.Application]::Run($form)
Write-PetRuntimeLog -Event 'run-returned'

#endregion
