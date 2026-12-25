#requires -Version 5.1
$ErrorActionPreference = 'Stop'

# Fixed delay: 10 minutes from the moment you run "break".
$DelaySeconds = 600
$YoutubeUrl = 'https://www.youtube.com/'
$ProfileDir = Join-Path $env:LOCALAPPDATA 'BreakLauncher\EdgeKioskProfile'
$LogPath = Join-Path $PSScriptRoot 'launcher.log'

function Write-Log {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $LogPath -Value ("{0:u} {1}" -f (Get-Date), $Message) -Encoding UTF8
    } catch {}
}

$mutex = New-Object System.Threading.Mutex($false, 'Local\BreakLauncherTimer')
$hasMutex = $false
$cursorHideCalls = 0
$cursorHidden = $false
$cursorAttached = $false
$cursorAttachedThread = [uint32]0

try {
    $hasMutex = $mutex.WaitOne(0)
    if (-not $hasMutex) {
        Write-Log 'A break countdown or kiosk session is already running; ignoring duplicate command.'
        return
    }

    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class BreakLauncherNative {
    [DllImport("user32.dll")]
    public static extern int ShowCursor(bool bShow);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(
        IntPtr hWnd, IntPtr hWndInsertAfter,
        int X, int Y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
}
'@ | Out-Null

    function Hide-BreakCursor {
        param([IntPtr]$WindowHandle)
        if ($script:cursorHidden) { return }

        # ShowCursor's visibility counter belongs to a GUI input thread, not to
        # the whole desktop. Attach this PowerShell thread to Edge's window thread
        # first so the counter change applies to the window actually under the pointer.
        [uint32]$edgeProcessId = 0
        $edgeThread = [BreakLauncherNative]::GetWindowThreadProcessId($WindowHandle, [ref]$edgeProcessId)
        $currentThread = [BreakLauncherNative]::GetCurrentThreadId()
        if ($edgeThread -eq 0) {
            Write-Log 'Could not identify the Edge window thread; cursor was not hidden.'
            return
        }

        if ($edgeThread -ne $currentThread) {
            $attached = [BreakLauncherNative]::AttachThreadInput($currentThread, $edgeThread, $true)
            if (-not $attached) {
                Write-Log 'AttachThreadInput failed; cursor was not hidden.'
                return
            }
            $script:cursorAttached = $true
            $script:cursorAttachedThread = $edgeThread
        }

        try {
            # Decrement until hidden. Keep the thread-input attachment active
            # until Restore-BreakCursor pairs every decrement with an increment.
            $count = [BreakLauncherNative]::ShowCursor($false)
            $script:cursorHideCalls = 1

            while ($count -ge 0 -and $script:cursorHideCalls -lt 20) {
                $count = [BreakLauncherNative]::ShowCursor($false)
                $script:cursorHideCalls++
            }

            $script:cursorHidden = $true
        }
        catch {
            if ($script:cursorAttached) {
                [void][BreakLauncherNative]::AttachThreadInput($currentThread, $script:cursorAttachedThread, $false)
                $script:cursorAttached = $false
                $script:cursorAttachedThread = [uint32]0
            }
            throw
        }
    }

    function Restore-BreakCursor {
        if (-not $script:cursorHidden -and -not $script:cursorAttached) { return }

        # Restore the counter while still attached to Edge's input thread.
        if ($script:cursorHidden) {
            for ($i = 0; $i -lt $script:cursorHideCalls; $i++) {
                [void][BreakLauncherNative]::ShowCursor($true)
            }
        }

        $script:cursorHideCalls = 0
        $script:cursorHidden = $false

        if ($script:cursorAttached) {
            $currentThread = [BreakLauncherNative]::GetCurrentThreadId()
            [void][BreakLauncherNative]::AttachThreadInput($currentThread, $script:cursorAttachedThread, $false)
            $script:cursorAttached = $false
            $script:cursorAttachedThread = [uint32]0
        }
    }

    function Get-ForegroundProcessId {
        $foreground = [BreakLauncherNative]::GetForegroundWindow()
        if ($foreground -eq [IntPtr]::Zero) { return [uint32]0 }

        [uint32]$processId = 0
        [void][BreakLauncherNative]::GetWindowThreadProcessId($foreground, [ref]$processId)
        return $processId
    }

    function Activate-KioskWindow {
        param([IntPtr]$WindowHandle)

        if ($WindowHandle -eq [IntPtr]::Zero) { return }

        # Restore, raise, and make the kiosk window topmost.
        [void][BreakLauncherNative]::ShowWindow($WindowHandle, 9) # SW_RESTORE
        [void][BreakLauncherNative]::SetWindowPos(
            $WindowHandle, [IntPtr](-1), 0, 0, 0, 0,
            ([uint32]0x0001 -bor [uint32]0x0002 -bor [uint32]0x0040)
        ) # TOPMOST | NOSIZE | NOMOVE | SHOWWINDOW

        # Nudge Windows' foreground policy, then request activation.
        $foreground = [BreakLauncherNative]::GetForegroundWindow()
        [uint32]$foregroundPid = 0
        $foregroundThread = [BreakLauncherNative]::GetWindowThreadProcessId($foreground, [ref]$foregroundPid)
        $currentThread = [BreakLauncherNative]::GetCurrentThreadId()
        $attached = $false

        if ($foregroundThread -ne 0 -and $foregroundThread -ne $currentThread) {
            $attached = [BreakLauncherNative]::AttachThreadInput($currentThread, $foregroundThread, $true)
        }

        try {
            # A brief Alt keystroke can permit foreground activation on Windows.
            [BreakLauncherNative]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero) # Alt down
            [BreakLauncherNative]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero) # Alt up
            [void][BreakLauncherNative]::BringWindowToTop($WindowHandle)
            [void][BreakLauncherNative]::SetForegroundWindow($WindowHandle)
        }
        finally {
            if ($attached) {
                [void][BreakLauncherNative]::AttachThreadInput($currentThread, $foregroundThread, $false)
            }
        }
    }

    Write-Log "Started. Waiting $DelaySeconds seconds."
    Start-Sleep -Seconds $DelaySeconds

    # Find Microsoft Edge.
    $edgeCandidates = @(
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    $edgePath = $edgeCandidates | Select-Object -First 1

    if (-not $edgePath) {
        $edgeCommand = Get-Command 'msedge.exe' -ErrorAction SilentlyContinue
        if ($edgeCommand) { $edgePath = $edgeCommand.Source }
    }

    if (-not $edgePath) {
        throw 'Microsoft Edge (msedge.exe) was not found. Install Edge, then run break again.'
    }

    New-Item -ItemType Directory -Path $ProfileDir -Force | Out-Null

    # A dedicated profile keeps this kiosk session separate from your normal Edge profile.
    # Edge kiosk mode opens an InPrivate fullscreen session; no normal YouTube login is used.
    $arguments = '--kiosk "' + $YoutubeUrl + '" --edge-kiosk-type=fullscreen --no-first-run --user-data-dir="' + $ProfileDir + '"'
    Write-Log "Launching Edge kiosk: $edgePath"

    [void][System.Diagnostics.Process]::Start($edgePath, $arguments)

    # Wait for the browser window to appear.
    $edgeWindowProcess = $null
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        $edgeWindowProcess = Get-Process -Name msedge -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } |
            Sort-Object StartTime -Descending |
            Select-Object -First 1

        if ($edgeWindowProcess) { break }
        Start-Sleep -Milliseconds 50
    }

    if (-not $edgeWindowProcess) {
        throw 'Edge started, but its kiosk window could not be detected.'
    }

    Write-Log "Kiosk window detected (PID $($edgeWindowProcess.Id))."

    # Activate Edge, checking foreground status frequently. Once Windows reports
    # Edge as foreground, hide the cursor in this same iteration (no extra poll delay).
    $activationDeadline = (Get-Date).AddSeconds(15)
    $nextActivationAttempt = [DateTime]::MinValue
    while ((Get-Date) -lt $activationDeadline) {
        try {
            $edgeWindowProcess.Refresh()
            if ($edgeWindowProcess.HasExited) { break }

            $handle = $edgeWindowProcess.MainWindowHandle
            if ($handle -eq [IntPtr]::Zero) {
                Start-Sleep -Milliseconds 20
                continue
            }

            if ((Get-ForegroundProcessId) -eq [uint32]$edgeWindowProcess.Id) {
                Hide-BreakCursor -WindowHandle $handle
                break
            }

            # Avoid repeatedly raising the window on every 20 ms foreground check.
            if ((Get-Date) -ge $nextActivationAttempt) {
                Activate-KioskWindow -WindowHandle $handle
                $nextActivationAttempt = (Get-Date).AddMilliseconds(200)

                # Check immediately after requesting activation, and hide without
                # waiting for the next polling iteration if the request succeeded.
                if ((Get-ForegroundProcessId) -eq [uint32]$edgeWindowProcess.Id) {
                    Hide-BreakCursor -WindowHandle $handle
                    break
                }
            }
        } catch {
            Write-Log "Activation retry: $($_.Exception.Message)"
        }

        Start-Sleep -Milliseconds 20
    }

    # Keep the pointer hidden only while the kiosk window is the active foreground window.
    # Poll at 20 ms and restore the normal cursor promptly if the user switches away.
    while ($true) {
        $edgeWindowProcess.Refresh()
        if ($edgeWindowProcess.HasExited) { break }

        if ((Get-ForegroundProcessId) -eq [uint32]$edgeWindowProcess.Id) {
            if (-not $cursorHidden) {
                Hide-BreakCursor -WindowHandle $edgeWindowProcess.MainWindowHandle
            }
        } else {
            Restore-BreakCursor
        }

        Start-Sleep -Milliseconds 20
    }

    Write-Log 'Edge kiosk closed.'
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show(
            "Break Launcher could not complete:`r`n`r`n$($_.Exception.Message)`r`n`r`nLog: $LogPath",
            'Break Launcher',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
    } catch {}
}
finally {
    try {
        if ('BreakLauncherNative' -as [type]) {
            if ($cursorHidden) {
                for ($i = 0; $i -lt $cursorHideCalls; $i++) {
                    [void][BreakLauncherNative]::ShowCursor($true)
                }
            }
            if ($cursorAttached) {
                $currentThread = [BreakLauncherNative]::GetCurrentThreadId()
                [void][BreakLauncherNative]::AttachThreadInput($currentThread, $cursorAttachedThread, $false)
            }
        }
    } catch {}

    if ($hasMutex) {
        try { $mutex.ReleaseMutex() } catch {}
    }
    $mutex.Dispose()
}
