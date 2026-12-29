# Keep window activation separate from account queries and artwork so it can be
# tested with an isolated WinForms fixture, without starting the desktop pet.
Add-Type -AssemblyName System.Windows.Forms

if (-not ('BalancePetForm' -as [type])) {
  $petWindowCode = @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class BalancePetForm : Form {
    const int GWL_EXSTYLE = -20;
    const int WS_EX_NOACTIVATE = 0x08000000;
    const int WS_EX_TOPMOST = 0x00000008;
    const int WM_MOUSEACTIVATE = 0x0021;
    const int MA_NOACTIVATE = 3;
    const uint SWP_NOSIZE = 0x0001;
    const uint SWP_NOMOVE = 0x0002;
    const uint SWP_NOZORDER = 0x0004;
    const uint SWP_NOACTIVATE = 0x0010;
    const uint SWP_FRAMECHANGED = 0x0020;
    const uint SWP_NOOWNERZORDER = 0x0200;
    bool noActivate = true;
    bool topMost;

    // GWL_EXSTYLE stores a 32-bit style value, including on 64-bit Windows.
    [DllImport("user32.dll", SetLastError = true)]
    static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll", SetLastError = true)]
    static extern int SetWindowLong(IntPtr hwnd, int index, int value);
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    // Form.CreateHandle reapplies its own TopMost property with an activating
    // SetWindowPos call. Keep that base property false and apply the desired
    // native topmost style ourselves, including across handle recreation.
    public new bool TopMost {
        get { return topMost; }
        set {
            if (topMost == value) return;
            if (IsHandleCreated) {
                if (!SetWindowPos(Handle, new IntPtr(value ? -1 : -2), 0, 0, 0, 0,
                    SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER))
                    throw new InvalidOperationException("SetWindowPos failed: " + Marshal.GetLastWin32Error());
            }
            topMost = value;
        }
    }

    // Prefer the closest side on the clicked monitor. A small work area can
    // force overlap, so positioning alone cannot guarantee a clickable menu.
    public static System.Drawing.Point MenuOrigin(System.Drawing.Rectangle work,
        System.Drawing.Rectangle pet, System.Drawing.Point click, System.Drawing.Size size) {
        const int gap = 6;
        int left = pet.Left - gap - size.Width, right = pet.Right + gap;
        int x = click.X;
        if (left >= work.Left && (right + size.Width > work.Right ||
            click.X - pet.Left <= pet.Right - click.X)) x = left;
        else if (right + size.Width <= work.Right) x = right;
        return new System.Drawing.Point(
            Math.Max(work.Left, Math.Min(x, work.Right - size.Width)),
            Math.Max(work.Top, Math.Min(click.Y, work.Bottom - size.Height)));
    }

    // WinForms sets TOPMOST before Opened. Another topmost window can still
    // move ahead during the same mouse message. Reassert the order once after
    // dispatch, with no activation, owner change, timer or persistent hook.
    public static void TrackMenu(ToolStripDropDown menu) {
        menu.Opened += OnMenuOpened;
        foreach (ToolStripItem item in menu.Items)
            if (item is ToolStripDropDownItem branch && branch.HasDropDownItems)
                TrackMenu(branch.DropDown);
    }

    static void OnMenuOpened(object sender, EventArgs args) {
        var menu = (ToolStripDropDown)sender;
        // Restore the whole open chain in order, including already open ancestors.
        while (menu.OwnerItem?.Owner is ToolStripDropDown parent) menu = parent;
        if (menu.IsHandleCreated && menu.Visible)
            menu.BeginInvoke((Action)(() => RaiseVisibleMenus(menu)));
    }

    static void RaiseVisibleMenus(ToolStripDropDown menu) {
        if (menu.IsDisposed || !menu.IsHandleCreated || !menu.Visible) return;
        SetWindowPos(menu.Handle, new IntPtr(-1), 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
        // A submenu might have opened before the queued callback ran.
        foreach (ToolStripItem item in menu.Items)
            if (item is ToolStripDropDownItem branch && branch.HasDropDownItems && branch.DropDown.Visible)
                RaiseVisibleMenus(branch.DropDown);
    }

    public bool NoActivate {
        get { return noActivate; }
        set {
            if (noActivate == value) return;
            if (IsHandleCreated) {
                int style = GetWindowLong(Handle, GWL_EXSTYLE);
                int next = value ? style | WS_EX_NOACTIVATE : style & ~WS_EX_NOACTIVATE;
                int previous = SetWindowLong(Handle, GWL_EXSTYLE, next);
                int error = Marshal.GetLastWin32Error();
                if (previous == 0 && error != 0) throw new InvalidOperationException("SetWindowLong failed: " + error);
                // Do not recreate the handle: that would discard its layered
                // bitmap and interrupt mouse capture while the pet is dragged.
                SetWindowPos(Handle, IntPtr.Zero, 0, 0, 0, 0,
                    SWP_NOSIZE | SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE |
                    SWP_FRAMECHANGED | SWP_NOOWNERZORDER);
            }
            noActivate = value;
        }
    }

    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X, Y; }
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] static extern IntPtr GetDesktopWindow();
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr hwnd, ref Point point);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder name, int capacity);

    // Check client bounds, since the outer frame of a maximized browser can span the screen.
    public static IntPtr FullscreenWindow(IntPtr own, System.Drawing.Rectangle monitor) {
        IntPtr window = GetForegroundWindow();
        if (window == IntPtr.Zero || window == own || window == GetShellWindow() ||
            window == GetDesktopWindow() || IsIconic(window)) return IntPtr.Zero;
        Rect rect;
        Point origin = new Point();
        if (!GetClientRect(window, out rect) || !ClientToScreen(window, ref origin) ||
            origin.X > monitor.Left + 1 || origin.Y > monitor.Top + 1 ||
            origin.X + rect.Right < monitor.Right - 1 || origin.Y + rect.Bottom < monitor.Bottom - 1)
            return IntPtr.Zero;
        var name = new System.Text.StringBuilder(128);
        GetClassName(window, name, name.Capacity);
        switch (name.ToString()) {
            case "Progman": case "WorkerW": case "Shell_TrayWnd": case "Shell_SecondaryTrayWnd":
                return IntPtr.Zero;
        }
        return window;
    }

    bool restoring;
    public void RestorePet() {
        restoring = true;
        try { Show(); } finally { restoring = false; }
    }

    protected override bool ShowWithoutActivation {
        get { return noActivate || restoring; }
    }

    protected override CreateParams CreateParams {
        get {
            CreateParams parameters = base.CreateParams;
            if (noActivate) parameters.ExStyle |= WS_EX_NOACTIVATE;
            else parameters.ExStyle &= ~WS_EX_NOACTIVATE;
            if (topMost) parameters.ExStyle |= WS_EX_TOPMOST;
            return parameters;
        }
    }

    protected override void WndProc(ref Message message) {
        if (noActivate && message.Msg == WM_MOUSEACTIVATE) {
            // MA_NOACTIVATE still delivers the mouse message. The EAT variant
            // would swallow the click and break interaction and dragging.
            message.Result = new IntPtr(MA_NOACTIVATE);
            return;
        }
        base.WndProc(ref message);
    }
}
'@
  Add-Type -TypeDefinition $petWindowCode -Language CSharp -ReferencedAssemblies @(
    [System.Windows.Forms.Form].Assembly.Location,
    [System.Windows.Forms.Message].Assembly.Location,
    [System.Drawing.Point].Assembly.Location,
    [System.ComponentModel.Component].Assembly.Location
  )
}

function Connect-PetContextMenu {
  param(
    [System.Windows.Forms.Form]$Form,
    [System.Windows.Forms.ContextMenuStrip]$Menu
  )
  # Do not assign Form.ContextMenuStrip or pass a source control to Show:
  # WinForms can activate that control's top-level form before opening a menu.
  [BalancePetForm]::TrackMenu($Menu)
  $petContextMenu = $Menu
  $Form.Add_MouseUp({
    param($sender, $event)
    if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
      $click = $sender.PointToScreen($event.Location)
      $work = [System.Windows.Forms.Screen]::FromPoint($click).WorkingArea
      $size = $petContextMenu.GetPreferredSize([Drawing.Size]::Empty)
      $petContextMenu.Show([BalancePetForm]::MenuOrigin($work, $sender.Bounds, $click, $size))
    }
  }.GetNewClosure())
}

function Get-PetCornerPosition {
  param([System.Drawing.Rectangle]$WorkArea, [System.Drawing.Size]$Size)
  return [System.Drawing.Point]::new(
    [Math]::Max($WorkArea.Left, $WorkArea.Right - $Size.Width - 40),
    [Math]::Max($WorkArea.Top, $WorkArea.Bottom - $Size.Height - 40))
}

function Test-PetOnScreen {
  param([System.Drawing.Rectangle]$VisibleBounds, [System.Drawing.Rectangle[]]$ScreenBounds, [switch]$CheckPixels)
  foreach ($screen in $ScreenBounds) {
    if ($screen.Contains($VisibleBounds)) { return $true }
    $patch = [Drawing.Rectangle]::Intersect($screen, $VisibleBounds)
    if ($patch.Width -lt 24 -or $patch.Height -lt 24) { continue }
    $patch.Offset(-$VisibleBounds.Left, -$VisibleBounds.Top)
    if (-not $CheckPixels -or [PetLayer]::CanGrab($patch)) { return $true }
  }
  return $false
}
