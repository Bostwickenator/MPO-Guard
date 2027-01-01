<#
.SYNOPSIS
    Prevents maximized windows on taskbar-less monitors from entering fullscreen
    MPO / Independent Flip without sacrificing screen real estate.

.DESCRIPTION
    Supports two lightweight 1-pixel strategies:
      - AppBar (default): Docks an invisible 1-physical-pixel AppBar to the bottom
        edge of each target monitor (default: monitors where WorkingArea == Bounds).
        Maximized windows become 1px shorter than the display (matching a monitor
        with a taskbar), while true fullscreen (F11 / video fullscreen) still covers
        100% of the screen and can use hardware MPO.
      - Pixel: Places a 1x1 click-through, always-on-top window at the bottom-right
        corner of each target monitor.

    Automatically listens for display topology changes (dock/undock, wake, Win+P)
    and re-applies or cleans up guards as monitors appear or disappear.
    Enforces a single running instance via a per-user Mutex.

.PARAMETER Mode
    AppBar (default) or Pixel.

.PARAMETER Target
    NoTaskbar (default) - monitors where WorkingArea == Bounds.
    Secondary           - all non-primary monitors.
    Primary             - primary monitor only.
    All                 - all monitors.
    List                - print monitor physical bounds/workareas and exit.

.PARAMETER Size
    Height in physical pixels for AppBar mode, or width/height for Pixel mode (default: 1).

.PARAMETER Alpha
    Opacity byte (1-255) for Pixel mode (default: 1; use 255 for an opaque black pixel).

.PARAMETER SmokeTest
    Register, print before/after workarea, immediately clean up, and exit (verification mode).

.EXAMPLE
    .\NoMpoGuard.ps1 -Target List
    .\NoMpoGuard.ps1
    .\NoMpoGuard.ps1 -Mode Pixel -Alpha 255
#>
[CmdletBinding()]
param(
    [ValidateSet('AppBar', 'Pixel')]
    [string]$Mode = 'AppBar',

    [ValidateSet('NoTaskbar', 'Secondary', 'Primary', 'All', 'List')]
    [string]$Target = 'NoTaskbar',

    [ValidateRange(1, 16)]
    [int]$Size = 1,

    [ValidateRange(1, 255)]
    [int]$Alpha = 1,

    [switch]$SmokeTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

public static class NoMpoGuardHost {
    [DllImport("user32.dll")]
    static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

    [DllImport("user32.dll")]
    static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);
    delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX lpmi);

    [DllImport("shell32.dll", CallingConvention = CallingConvention.StdCall)]
    static extern UIntPtr SHAppBarMessage(uint dwMessage, ref APPBARDATA pData);

    [DllImport("user32.dll")]
    static extern uint RegisterWindowMessage(string lpString);

    [DllImport("user32.dll")]
    static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint crKey, byte bAlpha, uint dwFlags);

    [DllImport("kernel32.dll")]
    static extern bool SetConsoleCtrlHandler(ConsoleCtrlDelegate HandlerRoutine, bool Add);
    delegate bool ConsoleCtrlDelegate(uint CtrlType);

    [DllImport("kernel32.dll")]
    static extern IntPtr GetConsoleWindow();

    static readonly IntPtr DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = new IntPtr(-4);
    static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);

    const uint ABM_NEW        = 0x00000000;
    const uint ABM_REMOVE     = 0x00000001;
    const uint ABM_QUERYPOS   = 0x00000002;
    const uint ABM_SETPOS     = 0x00000003;
    const uint ABE_BOTTOM     = 3;
    const uint ABN_POSCHANGED = 0x00000001;

    const int WS_EX_TOPMOST     = 0x00000008;
    const int WS_EX_TRANSPARENT = 0x00000020;
    const int WS_EX_TOOLWINDOW  = 0x00000080;
    const int WS_EX_LAYERED     = 0x00080000;
    const int WS_EX_NOACTIVATE  = 0x08000000;

    const uint SWP_NOACTIVATE = 0x0010;
    const uint SWP_SHOWWINDOW = 0x0040;
    const uint LWA_ALPHA      = 0x00000002;

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left, Top, Right, Bottom;
        public int Width  { get { return Right - Left; } }
        public int Height { get { return Bottom - Top; } }
        public override string ToString() {
            return string.Format("[{0},{1} -> {2},{3}] ({4}x{5})", Left, Top, Right, Bottom, Width, Height);
        }
        public bool EqualsRect(RECT o) {
            return Left == o.Left && Top == o.Top && Right == o.Right && Bottom == o.Bottom;
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX {
        public uint cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string szDevice;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct APPBARDATA {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uCallbackMessage;
        public uint uEdge;
        public RECT rc;
        public IntPtr lParam;
    }

    public class MonInfo {
        public IntPtr Handle;
        public string Device;
        public bool IsPrimary;
        public RECT Bounds;
        public RECT Work;
        public bool HasNoTaskbar { get { return Bounds.EqualsRect(Work); } }
    }

    static bool _dpiInitialized = false;
    static void EnsureDpiAware() {
        if (!_dpiInitialized) {
            SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            _dpiInitialized = true;
        }
    }

    public static List<MonInfo> GetMonitors() {
        EnsureDpiAware();
        var list = new List<MonInfo>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data) {
            var mi = new MONITORINFOEX();
            mi.cbSize = (uint)Marshal.SizeOf(typeof(MONITORINFOEX));
            if (GetMonitorInfo(hMon, ref mi)) {
                list.Add(new MonInfo {
                    Handle    = hMon,
                    Device    = mi.szDevice,
                    IsPrimary = (mi.dwFlags & 1) != 0,
                    Bounds    = mi.rcMonitor,
                    Work      = mi.rcWork
                });
            }
            return true;
        }, IntPtr.Zero);
        return list;
    }

    static MonInfo RefreshMonitor(IntPtr hMon) {
        var mi = new MONITORINFOEX();
        mi.cbSize = (uint)Marshal.SizeOf(typeof(MONITORINFOEX));
        if (GetMonitorInfo(hMon, ref mi)) {
            return new MonInfo {
                Handle    = hMon,
                Device    = mi.szDevice,
                IsPrimary = (mi.dwFlags & 1) != 0,
                Bounds    = mi.rcMonitor,
                Work      = mi.rcWork
            };
        }
        return null;
    }

    class AppBarForm : Form {
        readonly IntPtr _hMon;
        readonly int _height;
        readonly uint _cbMsg;
        bool _registered = false;

        public AppBarForm(MonInfo mon, int height) {
            _hMon = mon.Handle;
            _height = height;
            _cbMsg = RegisterWindowMessage("NoMpoGuard_AppBarCallback_" + mon.Device);

            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            BackColor = Color.Black;
            Opacity = 0.01;
            Bounds = new Rectangle(mon.Bounds.Left, mon.Bounds.Bottom - _height, mon.Bounds.Width, _height);
        }

        protected override CreateParams CreateParams {
            get {
                var cp = base.CreateParams;
                cp.ExStyle |= WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT;
                return cp;
            }
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        public void RegisterAndPosition() {
            var abd = new APPBARDATA();
            abd.cbSize = (uint)Marshal.SizeOf(typeof(APPBARDATA));
            abd.hWnd = this.Handle;
            abd.uCallbackMessage = _cbMsg;
            if (SHAppBarMessage(ABM_NEW, ref abd) != UIntPtr.Zero) {
                _registered = true;
                UpdatePosition();
            }
        }

        void UpdatePosition() {
            if (!_registered) return;
            var mon = RefreshMonitor(_hMon);
            if (mon == null) return;

            var abd = new APPBARDATA();
            abd.cbSize = (uint)Marshal.SizeOf(typeof(APPBARDATA));
            abd.hWnd = this.Handle;
            abd.uEdge = ABE_BOTTOM;
            abd.rc = new RECT {
                Left   = mon.Bounds.Left,
                Right  = mon.Bounds.Right,
                Top    = mon.Bounds.Bottom - _height,
                Bottom = mon.Bounds.Bottom
            };

            SHAppBarMessage(ABM_QUERYPOS, ref abd);
            abd.rc.Top = abd.rc.Bottom - _height;
            SHAppBarMessage(ABM_SETPOS, ref abd);

            SetWindowPos(this.Handle, IntPtr.Zero,
                abd.rc.Left, abd.rc.Top, abd.rc.Width, abd.rc.Height,
                SWP_NOACTIVATE | SWP_SHOWWINDOW);
        }

        public void Unregister() {
            if (_registered) {
                var abd = new APPBARDATA();
                abd.cbSize = (uint)Marshal.SizeOf(typeof(APPBARDATA));
                abd.hWnd = this.Handle;
                SHAppBarMessage(ABM_REMOVE, ref abd);
                _registered = false;
            }
        }

        protected override void WndProc(ref Message m) {
            if (_registered && m.Msg == (int)_cbMsg) {
                if ((uint)m.WParam == ABN_POSCHANGED) {
                    UpdatePosition();
                }
            }
            base.WndProc(ref m);
        }

        protected override void OnFormClosing(FormClosingEventArgs e) {
            Unregister();
            base.OnFormClosing(e);
        }
    }

    class PixelOverlayForm : Form {
        readonly MonInfo _mon;
        readonly int _size;
        readonly byte _alpha;

        public PixelOverlayForm(MonInfo mon, int size, byte alpha) {
            _mon = mon;
            _size = size;
            _alpha = alpha;

            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            BackColor = Color.Black;
            Bounds = new Rectangle(mon.Bounds.Right - _size, mon.Bounds.Bottom - _size, _size, _size);
        }

        protected override CreateParams CreateParams {
            get {
                var cp = base.CreateParams;
                cp.ExStyle |= WS_EX_TOPMOST | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED;
                return cp;
            }
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        public void ShowOverlay() {
            var h = this.Handle;
            SetLayeredWindowAttributes(h, 0, _alpha, LWA_ALPHA);
            SetWindowPos(h, HWND_TOPMOST,
                _mon.Bounds.Right - _size, _mon.Bounds.Bottom - _size, _size, _size,
                SWP_NOACTIVATE | SWP_SHOWWINDOW);
        }
    }

    // Hidden message-only host form so the message pump stays alive even when 0 monitors match
    // (e.g. booted undocked) and marshals DisplaySettingsChanged onto the UI thread.
    class GuardContext : ApplicationContext {
        readonly Form _host;
        readonly System.Windows.Forms.Timer _reapplyTimer;
        readonly List<Form> _activeForms = new List<Form>();
        readonly string _mode;
        readonly string _target;
        readonly int _size;
        readonly byte _alpha;
        bool _reapplying = false;

        public GuardContext(string mode, string target, int size, byte alpha) {
            _mode = mode;
            _target = target;
            _size = size;
            _alpha = alpha;

            _host = new Form {
                ShowInTaskbar = false,
                FormBorderStyle = FormBorderStyle.None,
                Opacity = 0,
                Size = new Size(0, 0),
                StartPosition = FormStartPosition.Manual,
                Location = new Point(-32000, -32000)
            };
            var _ = _host.Handle; // force handle creation for BeginInvoke

            _reapplyTimer = new System.Windows.Forms.Timer { Interval = 1500 };
            _reapplyTimer.Tick += delegate {
                _reapplyTimer.Stop();
                ReapplyGuards();
            };

            SystemEvents.DisplaySettingsChanged += OnDisplaySettingsChanged;
            SystemEvents.SessionEnding += OnSessionEnding;

            ReapplyGuards();
        }

        void OnDisplaySettingsChanged(object sender, EventArgs e) {
            if (_reapplying || _host.IsDisposed) return;
            try {
                _host.BeginInvoke((Action)delegate {
                    if (!_reapplying) {
                        _reapplyTimer.Stop();
                        _reapplyTimer.Start();
                    }
                });
            } catch { }
        }

        void OnSessionEnding(object sender, SessionEndingEventArgs e) {
            Shutdown();
        }

        public void ReapplyGuards() {
            _reapplying = true;
            try {
                ClearActiveForms();
                var all = GetMonitors();

                Console.WriteLine("[{0:HH:mm:ss}] Detected monitors (physical pixels):", DateTime.Now);
                for (int i = 0; i < all.Count; i++) {
                    var m = all[i];
                    Console.WriteLine("  [{0}] {1} {2} Bounds={3} Work={4} {5}",
                        i, m.Device, m.IsPrimary ? "(Primary)  " : "(Secondary)",
                        m.Bounds, m.Work, m.HasNoTaskbar ? "[NO TASKBAR]" : "[has taskbar]");
                }

                var selected = new List<MonInfo>();
                foreach (var m in all) {
                    if (_target == "All") selected.Add(m);
                    else if (_target == "Primary" && m.IsPrimary) selected.Add(m);
                    else if (_target == "Secondary" && !m.IsPrimary) selected.Add(m);
                    else if (_target == "NoTaskbar" && m.HasNoTaskbar) selected.Add(m);
                }

                if (selected.Count == 0) {
                    Console.WriteLine("No monitors match Target='{0}' right now; waiting for display changes...", _target);
                    return;
                }

                foreach (var m in selected) {
                    if (_mode == "AppBar") {
                        var f = new AppBarForm(m, _size);
                        f.Show();
                        f.RegisterAndPosition();
                        _activeForms.Add(f);
                        var after = RefreshMonitor(m.Handle);
                        Console.WriteLine("AppBar active on {0}: Work {1} -> {2}",
                            m.Device, m.Work, after != null ? after.Work.ToString() : "?");
                    } else {
                        var f = new PixelOverlayForm(m, _size, _alpha);
                        f.ShowOverlay();
                        _activeForms.Add(f);
                        Console.WriteLine("Topmost {0}x{0} click-through pixel (alpha={1}) active on {2} at ({3},{4})",
                            _size, _alpha, m.Device, m.Bounds.Right - _size, m.Bounds.Bottom - _size);
                    }
                }
            } finally {
                // Allow any ABM_SETPOS notifications to drain before re-enabling DisplaySettingsChanged
                Application.DoEvents();
                _reapplying = false;
            }
        }

        public void ClearActiveForms() {
            foreach (var f in _activeForms) {
                try {
                    var ab = f as AppBarForm;
                    if (ab != null) ab.Unregister();
                    if (!f.IsDisposed) f.Close();
                } catch { }
            }
            _activeForms.Clear();
        }

        public void Shutdown() {
            SystemEvents.DisplaySettingsChanged -= OnDisplaySettingsChanged;
            SystemEvents.SessionEnding -= OnSessionEnding;
            try {
                if (!_host.IsDisposed && _host.IsHandleCreated) {
                    _host.BeginInvoke((Action)delegate {
                        _reapplyTimer.Stop();
                        ClearActiveForms();
                        _host.Close();
                        ExitThread();
                    });
                } else {
                    ClearActiveForms();
                    ExitThread();
                }
            } catch {
                ClearActiveForms();
            }
        }

        protected override void Dispose(bool disposing) {
            if (disposing) {
                SystemEvents.DisplaySettingsChanged -= OnDisplaySettingsChanged;
                SystemEvents.SessionEnding -= OnSessionEnding;
                _reapplyTimer.Dispose();
                ClearActiveForms();
                if (!_host.IsDisposed) _host.Dispose();
            }
            base.Dispose(disposing);
        }
    }

    static ConsoleCtrlDelegate _ctrlHandler;

    public static void Run(string mode, string target, int size, int alpha, bool smokeTest) {
        EnsureDpiAware();

        if (target == "List") {
            var all = GetMonitors();
            Console.WriteLine("Detected monitors (physical pixels):");
            for (int i = 0; i < all.Count; i++) {
                var m = all[i];
                Console.WriteLine("  [{0}] {1} {2} Bounds={3} Work={4} {5}",
                    i, m.Device, m.IsPrimary ? "(Primary)  " : "(Secondary)",
                    m.Bounds, m.Work, m.HasNoTaskbar ? "[NO TASKBAR]" : "[has taskbar]");
            }
            return;
        }

        Mutex singleInstance = null;
        if (!smokeTest) {
            bool createdNew;
            singleInstance = new Mutex(true, @"Local\NoMpoGuard_SingleInstance", out createdNew);
            if (!createdNew) {
                Console.WriteLine("NoMpoGuard is already running. Exiting duplicate instance.");
                singleInstance.Dispose();
                return;
            }
        }

        GuardContext ctx = null;
        try {
            ctx = new GuardContext(mode, target, size, (byte)alpha);

            if (smokeTest) {
                Application.DoEvents();
                Thread.Sleep(250);
                var mons = GetMonitors();
                ctx.ClearActiveForms();
                Console.WriteLine("SmokeTest cleanup complete. Restored workareas:");
                foreach (var m in mons) {
                    var restored = RefreshMonitor(m.Handle);
                    Console.WriteLine("  {0}: Work={1}", m.Device, restored != null ? restored.Work.ToString() : "?");
                }
                return;
            }

            if (GetConsoleWindow() != IntPtr.Zero) {
                _ctrlHandler = delegate(uint ctrlType) {
                    if (ctx != null) ctx.Shutdown();
                    return true;
                };
                SetConsoleCtrlHandler(_ctrlHandler, true);
            }

            Console.WriteLine("NoMpoGuard running in {0} mode (watching display hot-plug). Press Ctrl+C to stop.", mode);
            Application.Run(ctx);
        } finally {
            if (_ctrlHandler != null) {
                SetConsoleCtrlHandler(_ctrlHandler, false);
                _ctrlHandler = null;
            }
            if (ctx != null) ctx.Dispose();
            if (singleInstance != null) {
                try { singleInstance.ReleaseMutex(); } catch { }
                singleInstance.Dispose();
            }
        }
    }
}
"@

[NoMpoGuardHost]::Run($Mode, $Target, $Size, $Alpha, [bool]$SmokeTest)
