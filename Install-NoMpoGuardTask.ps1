<#
.SYNOPSIS
    Installs, manages, or removes the per-user NoMpoGuard logon scheduled task.

.DESCRIPTION
    Run NoMpoGuard.ps1 directly first to verify it fixes the issue on your display
    setup. Once confirmed, run this script to register it as a headless background
    task that starts automatically at logon (no administrator privileges required).

    Uses a per-user interactive Scheduled Task rather than a Session 0 Windows
    Service because AppBars (SHAppBarMessage) must run inside your desktop session.

.PARAMETER Action
    Install   - Register and start the logon task (default).
    Uninstall - Stop and remove the logon task.
    Status    - Show task state and current monitor bounds/workareas.
    Start     - Start the registered task.
    Stop      - Stop the running task.

.PARAMETER Mode
    Guard mode passed to NoMpoGuard.ps1: AppBar (default) or Pixel.

.PARAMETER Target
    Monitor selection passed to NoMpoGuard.ps1: NoTaskbar (default), Secondary, Primary, or All.

.PARAMETER Size
    Height in physical pixels for AppBar mode, or width/height for Pixel mode (default: 1).

.PARAMETER Alpha
    Opacity byte (1-255) for Pixel mode (default: 1).

.PARAMETER TaskName
    Scheduled Task name (default: NoMpoGuard).

.EXAMPLE
    .\Install-NoMpoGuardTask.ps1
    .\Install-NoMpoGuardTask.ps1 -Action Status
    .\Install-NoMpoGuardTask.ps1 -Action Uninstall
    .\Install-NoMpoGuardTask.ps1 -Mode Pixel -Alpha 255
#>
[CmdletBinding()]
param(
    [ValidateSet('Install', 'Uninstall', 'Status', 'Start', 'Stop')]
    [string]$Action = 'Install',

    [ValidateSet('AppBar', 'Pixel')]
    [string]$Mode = 'AppBar',

    [ValidateSet('NoTaskbar', 'Secondary', 'Primary', 'All')]
    [string]$Target = 'NoTaskbar',

    [ValidateRange(1, 16)]
    [int]$Size = 1,

    [ValidateRange(1, 255)]
    [int]$Alpha = 1,

    [string]$TaskName = 'NoMpoGuard'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptPath = Join-Path $PSScriptRoot 'NoMpoGuard.ps1'
if (-not (Test-Path -LiteralPath $ScriptPath)) {
    throw "Could not find NoMpoGuard.ps1 alongside this script at: $ScriptPath"
}

function Stop-NoMpoGuardProcesses {
    $existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $existingTask -and $existingTask.State -eq 'Running') {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 400
    }

    $procs = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '-File.*NoMpoGuard\.ps1' }
    foreach ($p in $procs) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if ($procs) {
        Start-Sleep -Milliseconds 400
    }
}

function Show-Status {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $task) {
        Write-Host "Scheduled Task '$TaskName': NOT INSTALLED" -ForegroundColor Yellow
    } else {
        $info = Get-ScheduledTaskInfo -TaskName $TaskName
        Write-Host "Scheduled Task '$TaskName': $($task.State)" -ForegroundColor Cyan
        Write-Host "  Command:  $($task.Actions[0].Execute) $($task.Actions[0].Arguments)"
        Write-Host "  Last run: $($info.LastRunTime)"
    }
    Write-Host ""
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath -Target List
}

switch ($Action) {
    'Status' {
        Show-Status
    }

    'Start' {
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -eq $task) {
            throw "Scheduled Task '$TaskName' is not installed. Run .\Install-NoMpoGuardTask.ps1 first."
        }
        Start-ScheduledTask -TaskName $TaskName
        Start-Sleep -Seconds 2
        Show-Status
    }

    'Stop' {
        Stop-NoMpoGuardProcesses
        Write-Host "Stopped '$TaskName'." -ForegroundColor Yellow
        Show-Status
    }

    'Uninstall' {
        Stop-NoMpoGuardProcesses
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -ne $task) {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
            Write-Host "Removed Scheduled Task '$TaskName'." -ForegroundColor Green
        } else {
            Write-Host "Scheduled Task '$TaskName' was not installed." -ForegroundColor Yellow
        }
        Write-Host ""
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath -Target List
    }

    'Install' {
        Stop-NoMpoGuardProcesses

        $psArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`""
        if ($Mode   -ne 'AppBar')    { $psArgs += " -Mode $Mode" }
        if ($Target -ne 'NoTaskbar') { $psArgs += " -Target $Target" }
        if ($Size   -ne 1)           { $psArgs += " -Size $Size" }
        if ($Mode   -eq 'Pixel' -and $Alpha -ne 1) { $psArgs += " -Alpha $Alpha" }

        $userId    = "$env:USERDOMAIN\$env:USERNAME"
        $taskAct   = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe $psArgs"
        $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $userId
        $principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
        $settings  = New-ScheduledTaskSettingsSet `
            -AllowStartIfOnBatteries `
            -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit ([TimeSpan]::Zero) `
            -MultipleInstances IgnoreNew `
            -StartWhenAvailable `
            -RestartCount 3 `
            -RestartInterval (New-TimeSpan -Minutes 1)

        Register-ScheduledTask `
            -TaskName $TaskName `
            -Action $taskAct `
            -Trigger $trigger `
            -Principal $principal `
            -Settings $settings `
            -Description 'Docks an invisible 1px bottom AppBar on taskbar-less monitors to prevent Windows 11 / AMD MPO maximized cursor lockups.' `
            -Force | Out-Null

        Start-ScheduledTask -TaskName $TaskName
        Start-Sleep -Seconds 3

        Write-Host "Installed and started '$TaskName' (runs automatically at logon)." -ForegroundColor Green
        Write-Host ""
        Show-Status
    }
}
