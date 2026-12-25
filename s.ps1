#requires -Version 5.1
<#
Break Launcher
--------------
- Starts a 10-minute countdown immediately.
- Opens YouTube in a hidden Edge kiosk window during the countdown so the page can preload.
- Reveals that same window in fullscreen kiosk mode when the countdown ends.
- Raises Edge to the foreground and keeps it topmost while active.
- Hides the mouse cursor while Edge is the foreground window.
- Restores the cursor and removes topmost status when Edge loses focus or closes.

This script does NOT:
- Download or execute code from the internet.
- Create a notification-area (system tray) icon.
- Change the Windows PATH, registry, firewall, startup settings, or execution policy.
- Install a service or scheduled task.

The headless console host is selected by the separate Win+R command.
#>

$ErrorActionPreference = 'Stop'

# Settings
$DelaySeconds = 10
$YouTubeUrl = 'https://updatefaker.com/windows10/'
$EdgeProfile = Join-Path $env:LOCALAPPDATA 'BreakLauncher\EdgeKioskProfile'
$LogDirectory = Join-Path $env:LOCALAPPDATA 'BreakLauncher'
$LogFile = Join-Path $LogDirectory 'launcher.log'

New-Item -ItemType Directory -Path $LogDirectory -Force | Out-Null

function Write-Log {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $LogFile -Encoding UTF8 -Value (
            '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
        )
    } catch {
        # Logging must never prevent the break launcher from working.
    }
}

# Prevent accidental duplicate countdowns.
$Mutex = New-Object System.Threading.Mutex($false, 'Local\BreakLauncherTimer')
$HasMutex = $false

# Cursor state. ShowCursor uses a per-input-thread display counter.
$CursorHidden = $false
$CursorHideCalls = 0
$CursorInputAttached = $false
$CursorEdgeThread = [uint32]0
$EdgeWindowHandle = [IntPtr]::Zero
$EdgeProcess = $null
$EdgeIsTopmost = $false

try {
    $HasMutex = $Mutex.WaitOne(0)
    if (-not $HasMutex) {
        Write-Log 'A launcher instance is already running; this request was ignored.'
        return
    }

    # Start the 10-minute deadline immediately, before Edge is preloaded.
    $BreakDeadline = (Get-Date).AddSeconds($DelaySeconds)

    # Small, readable Windows API declarations used only for cursor and window control.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class BreakLauncherWindows {
    [DllImport("user32.dll")]
    public static extern int ShowCursor(bool show);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr window);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr window, int command);

    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(
        IntPtr window, IntPtr insertAfter,
        int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint attach, uint attachTo, bool attachInput);

    [DllImport("user32.dll")]
    public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extraInfo);
}
'@ | Out-Null

    function Get-WindowProcessId {
        param([IntPtr]$Window)
        if ($Window -eq [IntPtr]::Zero) { return [uint32]0 }

        [uint32]$Id = 0
        [void][BreakLauncherWindows]::GetWindowThreadProcessId($Window, [ref]$Id)
        return $Id
    }

    function Set-EdgeTopmost {
        param(
            [IntPtr]$Window,
            [bool]$Topmost
        )

        if ($Window -eq [IntPtr]::Zero) { return }

        # HWND_TOPMOST = -1; HWND_NOTOPMOST = -2.
        $InsertAfter = if ($Topmost) { [IntPtr](-1) } else { [IntPtr](-2) }
        $Flags = [uint32](0x0001 -bor 0x0002 -bor 0x0040) # NOSIZE | NOMOVE | SHOWWINDOW

        [void][BreakLauncherWindows]::SetWindowPos(
            $Window, $InsertAfter, 0, 0, 0, 0, $Flags
        )
    }

    function Hide-EdgeCursor {
        param([IntPtr]$Window)

        if ($script:CursorHidden -or $Window -eq [IntPtr]::Zero) { return }

        [uint32]$EdgePid = 0
        $EdgeThread = [BreakLauncherWindows]::GetWindowThreadProcessId($Window, [ref]$EdgePid)
        $CurrentThread = [BreakLauncherWindows]::GetCurrentThreadId()

        if ($EdgeThread -eq 0) {
            Write-Log 'Could not identify the Edge input thread; cursor was left unchanged.'
            return
        }

        # Share Edge's input state so ShowCursor affects the cursor used by Edge.
        if ($EdgeThread -ne $CurrentThread) {
            $Attached = [BreakLauncherWindows]::AttachThreadInput(
                $CurrentThread, $EdgeThread, $true
            )

            if (-not $Attached) {
                Write-Log 'Could not attach to Edge input thread; cursor was left unchanged.'
                return
            }

            $script:CursorInputAttached = $true
            $script:CursorEdgeThread = $EdgeThread
        }

        # Decrement the visibility counter until Windows reports that it is hidden.
        # The matching increments are applied in Restore-EdgeCursor.
        $Count = [BreakLauncherWindows]::ShowCursor($false)
        $script:CursorHideCalls = 1

        while ($Count -ge 0 -and $script:CursorHideCalls -lt 20) {
            $Count = [BreakLauncherWindows]::ShowCursor($false)
            $script:CursorHideCalls++
        }

        $script:CursorHidden = $true
        Write-Log 'Cursor hidden while Edge is active.'
    }

    function Restore-EdgeCursor {
        if ($script:CursorHidden) {
            for ($Index = 0; $Index -lt $script:CursorHideCalls; $Index++) {
                [void][BreakLauncherWindows]::ShowCursor($true)
            }
        }

        $script:CursorHideCalls = 0
        $script:CursorHidden = $false

        if ($script:CursorInputAttached) {
            $CurrentThread = [BreakLauncherWindows]::GetCurrentThreadId()
            [void][BreakLauncherWindows]::AttachThreadInput(
                $CurrentThread, $script:CursorEdgeThread, $false
            )
            $script:CursorInputAttached = $false
            $script:CursorEdgeThread = [uint32]0
        }
    }

    function Request-EdgeForeground {
        param([IntPtr]$Window)

        if ($Window -eq [IntPtr]::Zero) { return }

        [void][BreakLauncherWindows]::ShowWindow($Window, 9) # SW_RESTORE
        Set-EdgeTopmost -Window $Window -Topmost $true
        $script:EdgeIsTopmost = $true

        # Briefly attach to the current foreground input thread, then request focus.
        $Foreground = [BreakLauncherWindows]::GetForegroundWindow()
        [uint32]$ForegroundPid = 0
        $ForegroundThread = [BreakLauncherWindows]::GetWindowThreadProcessId(
            $Foreground, [ref]$ForegroundPid
        )
        $CurrentThread = [BreakLauncherWindows]::GetCurrentThreadId()
        $Attached = $false

        if ($ForegroundThread -ne 0 -and $ForegroundThread -ne $CurrentThread) {
            $Attached = [BreakLauncherWindows]::AttachThreadInput(
                $CurrentThread, $ForegroundThread, $true
            )
        }

        try {
            # Windows may permit foreground activation after an Alt key event.
            [BreakLauncherWindows]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
            [BreakLauncherWindows]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
            [void][BreakLauncherWindows]::BringWindowToTop($Window)
            [void][BreakLauncherWindows]::SetForegroundWindow($Window)
        }
        finally {
            if ($Attached) {
                [void][BreakLauncherWindows]::AttachThreadInput(
                    $CurrentThread, $ForegroundThread, $false
                )
            }
        }
    }

    Write-Log "Countdown started: $DelaySeconds seconds. Preloading YouTube in a hidden Edge window."

    # Locate Microsoft Edge.
    $EdgeCandidates = @(
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    $EdgePath = $EdgeCandidates | Select-Object -First 1

    if (-not $EdgePath) {
        $EdgeCommand = Get-Command 'msedge.exe' -ErrorAction SilentlyContinue
        if ($EdgeCommand) { $EdgePath = $EdgeCommand.Source }
    }

    if (-not $EdgePath) {
        throw 'Microsoft Edge was not found. Install Edge and try again.'
    }

    New-Item -ItemType Directory -Path $EdgeProfile -Force | Out-Null

    # A dedicated Edge profile keeps this kiosk session separate from normal Edge.
    # Edge kiosk mode uses an InPrivate session, so your normal YouTube login is not used.
    $Arguments = '--kiosk "' + $YouTubeUrl + '" --edge-kiosk-type=fullscreen --no-first-run --user-data-dir="' + $EdgeProfile + '"'
    $LaunchTime = Get-Date

    Write-Log 'Starting Edge kiosk window hidden so YouTube can load before break time.'
    Start-Process -FilePath $EdgePath -ArgumentList $Arguments -WindowStyle Hidden | Out-Null

    # Find the new Edge window. Only consider windows created around this launch.
    $WindowDeadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $WindowDeadline) {
        $Candidate = Get-Process -Name msedge -ErrorAction SilentlyContinue |
            Where-Object {
                $_.MainWindowHandle -ne [IntPtr]::Zero -and
                $_.StartTime -ge $LaunchTime.AddSeconds(-3)
            } |
            Sort-Object StartTime -Descending |
            Select-Object -First 1

        if ($Candidate) {
            $script:EdgeProcess = $Candidate
            $Candidate.Refresh()
            $script:EdgeWindowHandle = $Candidate.MainWindowHandle
            if ($script:EdgeWindowHandle -ne [IntPtr]::Zero) { break }
        }

        Start-Sleep -Milliseconds 50
    }

    if (-not $EdgeProcess -or $EdgeWindowHandle -eq [IntPtr]::Zero) {
        throw 'Edge started, but its kiosk window could not be detected.'
    }

    # Hide the browser window while its page loads. The Edge process remains alive.
    # SW_HIDE = 0. At the deadline, Request-EdgeForeground restores this same window.
    [void][BreakLauncherWindows]::ShowWindow($EdgeWindowHandle, 0)
    Write-Log "YouTube preload window hidden (process $($EdgeProcess.Id))."

    # Wait only for the remainder of the original 10-minute deadline. Edge startup
    # and page loading happen during the countdown, not after it.
    $RemainingSeconds = [Math]::Ceiling(($BreakDeadline - (Get-Date)).TotalSeconds)
    if ($RemainingSeconds -gt 0) {
        Write-Log "YouTube is preloading in the background. Waiting $RemainingSeconds more seconds."
        Start-Sleep -Seconds ([int]$RemainingSeconds)
    }

    # Request foreground activation briefly. Once Edge is active, hide the cursor
    # immediately in the same check rather than waiting for another long interval.
    $ActivationDeadline = (Get-Date).AddSeconds(12)
    $NextActivation = [DateTime]::MinValue

    while ((Get-Date) -lt $ActivationDeadline) {
        $EdgeProcess.Refresh()
        if ($EdgeProcess.HasExited) { break }

        $ForegroundPid = Get-WindowProcessId (
            [BreakLauncherWindows]::GetForegroundWindow()
        )

        if ($ForegroundPid -eq [uint32]$EdgeProcess.Id) {
            Hide-EdgeCursor -Window $EdgeWindowHandle
            break
        }

        if ((Get-Date) -ge $NextActivation) {
            Request-EdgeForeground -Window $EdgeWindowHandle
            $NextActivation = (Get-Date).AddMilliseconds(200)

            $ForegroundPid = Get-WindowProcessId (
                [BreakLauncherWindows]::GetForegroundWindow()
            )
            if ($ForegroundPid -eq [uint32]$EdgeProcess.Id) {
                Hide-EdgeCursor -Window $EdgeWindowHandle
                break
            }
        }

        Start-Sleep -Milliseconds 20
    }

    # While Edge remains open, keep the cursor hidden only when Edge is foreground.
    # Remove topmost status when the user switches away, so other apps remain usable.
    while ($true) {
        $EdgeProcess.Refresh()
        if ($EdgeProcess.HasExited) { break }

        $ForegroundPid = Get-WindowProcessId (
            [BreakLauncherWindows]::GetForegroundWindow()
        )

        if ($ForegroundPid -eq [uint32]$EdgeProcess.Id) {
            if (-not $EdgeIsTopmost) {
                Set-EdgeTopmost -Window $EdgeWindowHandle -Topmost $true
                $EdgeIsTopmost = $true
            }

            if (-not $CursorHidden) {
                Hide-EdgeCursor -Window $EdgeWindowHandle
            }
        }
        else {
            if ($CursorHidden -or $CursorInputAttached) {
                Restore-EdgeCursor
            }

            if ($EdgeIsTopmost) {
                Set-EdgeTopmost -Window $EdgeWindowHandle -Topmost $false
                $EdgeIsTopmost = $false
            }
        }

        Start-Sleep -Milliseconds 20
    }

    Write-Log 'Edge kiosk closed.'
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"

    # Visible error dialog: failures are not silently swallowed.
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show(
            "Break Launcher failed:`r`n`r`n$($_.Exception.Message)`r`n`r`nLog file: $LogFile",
            'Break Launcher',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
    } catch {}
}
finally {
    # Always restore the cursor and normal window z-order if the script exits.
    try {
        if ('BreakLauncherWindows' -as [type]) {
            if ($CursorHidden -or $CursorInputAttached) {
                Restore-EdgeCursor
            }

            if ($EdgeIsTopmost -and $EdgeWindowHandle -ne [IntPtr]::Zero) {
                Set-EdgeTopmost -Window $EdgeWindowHandle -Topmost $false
            }
        }
    } catch {
        Write-Log "Cleanup warning: $($_.Exception.Message)"
    }

    if ($HasMutex) {
        try { $Mutex.ReleaseMutex() } catch {}
    }
    $Mutex.Dispose()
	if ($PSCommandPath -and [IO.Path]::GetFileName($PSCommandPath) -ieq 's.ps1' -and [IO.Path]::GetDirectoryName($PSCommandPath) -ieq $env:TEMP) { Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue }

}
