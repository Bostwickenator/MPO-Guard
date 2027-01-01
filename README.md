# MPO-Guard

A tiny, zero-dependency Windows PowerShell/C# workaround for Windows 11 Multi-Plane Overlay (MPO) glitches on maximized windows—such as frozen hardware mouse cursor translation (where the cursor icon changes on hover and clicks work, but the cursor stays stuck in place) or 1 fps idle frame stalls in Chromium/Electron apps (Chrome, Edge, VS Code, Discord) on secondary monitors without a taskbar.

## Why this works

When a monitor has no taskbar (`WorkingArea == Bounds`), maximizing a window makes it cover 100% of the physical display. Windows DWM can then promote that maximized window into **Hardware Composed: Independent Flip (MPO)**, triggering cursor-plane lockups and frame-pacing bugs on affected GPU drivers (commonly AMD Radeon / RDNA 3+ and some NVIDIA setups).

Instead of disabling MPO globally in the registry (`OverlayTestMode = 5`) or giving up 48–60px of screen space to a taskbar on every monitor, **`NoMpoGuard.ps1`** docks an invisible **1-physical-pixel AppBar** (`SHAppBarMessage`) to the bottom edge of any taskbar-less monitor:

- Reserves **1 physical pixel** (e.g. `3840×2159` on a 4K display — invisible in practice).
- Prevents **maximized** windows from covering 100% of the display and entering fullscreen Independent Flip.
- **Still allows true fullscreen apps** (`F11`, fullscreen video, games) to cover 100% of the screen and use hardware MPO normally.
- **Hot-plug aware:** Automatically reacts to dock/undock, wake, and `Win+P` changes (`DisplaySettingsChanged`) and cleanly restores full monitor workareas on exit.

## Requirements

- Windows 10 / 11 (tested on Windows 11 26H2 with Per-Monitor V2 DPI scaling)
- Windows PowerShell 5.1+ (no external modules or administrator privileges required)

## Step 1: Test it interactively first

Before installing anything to run at logon, run `NoMpoGuard.ps1` directly to confirm it resolves the glitch on your monitor setup:

```powershell
# Optional: inspect monitors (physical pixels) and see which ones lack a taskbar
.\NoMpoGuard.ps1 -Target List

# Run interactively with the default 1px invisible bottom AppBar on taskbar-less monitors
.\NoMpoGuard.ps1
```

If Chrome (or another app) is already maximized on that monitor, unmaximize and re-maximize it once so it snaps to the updated workarea. Press **`Ctrl+C`** (or close the console) to stop and cleanly restore the original monitor workarea.

### Alternative options

```powershell
# Alternative mode: place a 1x1 click-through always-on-top pixel at the bottom-right corner
.\NoMpoGuard.ps1 -Mode Pixel
.\NoMpoGuard.ps1 -Mode Pixel -Alpha 255

# Quick self-test (applies briefly, prints before/after workarea, immediately restores and exits)
.\NoMpoGuard.ps1 -SmokeTest
```

| Parameter | Default | Description |
| :--- | :--- | :--- |
| `-Mode` | `AppBar` | `AppBar` (1px bottom workarea reservation) or `Pixel` (1×1 click-through topmost overlay) |
| `-Target` | `NoTaskbar` | `NoTaskbar` (`WorkingArea == Bounds`), `Secondary`, `Primary`, `All`, or `List` |
| `-Size` | `1` | Height in physical pixels (`AppBar`) or width/height (`Pixel`), `1`–`16` |
| `-Alpha` | `1` | Opacity byte (`1`–`255`) for `Pixel` mode |
| `-SmokeTest` | `$false` | Apply briefly, verify workarea delta, clean up, and exit |

## Step 2: Register to run automatically at logon

Once you've verified `NoMpoGuard.ps1` works for you, use **`Install-NoMpoGuardTask.ps1`** to register it as a headless background task that starts automatically every time you sign in (no admin rights required):

```powershell
# Register and start the logon task (uses AppBar mode on taskbar-less monitors by default)
.\Install-NoMpoGuardTask.ps1

# Check status and live monitor workareas
.\Install-NoMpoGuardTask.ps1 -Action Status

# Stop or uninstall cleanly
.\Install-NoMpoGuardTask.ps1 -Action Stop
.\Install-NoMpoGuardTask.ps1 -Action Uninstall
```

*(It registers a per-user interactive Scheduled Task via `conhost.exe --headless` rather than a Session 0 Windows Service, because AppBars must run inside your active desktop session. You can also pass `-Mode`, `-Target`, `-Size`, or `-Alpha` to `Install-NoMpoGuardTask.ps1` if you want non-default settings persisted.)*

## License

MIT — see [LICENSE](LICENSE).
