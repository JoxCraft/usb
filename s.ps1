#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$DelaySeconds = 300
$YouTubeUrl = 'https://updatefaker.com/windows10/'
$BrowserProfile = $null
$BrowserName = $null
$BrowserProcessName = $null
$BrowserPath = $null
$Mutex = New-Object System.Threading.Mutex($false, 'Local\BreakLauncherTimer')
$HasMutex = $false
$CursorHidden = $false
$CursorHideCalls = 0
$CursorInputAttached = $false
$CursorBrowserThread = [uint32]0
$BrowserWindowHandle = [IntPtr]::Zero
$BrowserProcess = $null
$BrowserIsTopmost = $false
$p='HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU';$k=Get-Item $p;$n=@($k.GetValueNames()|Where-Object{$_ -ne 'MRUList' -and [string]$k.GetValue($_) -like '*s.ps1*'});$n|ForEach-Object{Remove-ItemProperty -Path $p -Name $_};$m=[string]$k.GetValue('MRUList');Set-ItemProperty -Path $p -Name MRUList -Value (-join ($m.ToCharArray()|Where-Object{$_ -notin $n}))
try {
$HasMutex = $Mutex.WaitOne(0)
if (-not $HasMutex) {
return
}
$BreakDeadline = (Get-Date).AddSeconds($DelaySeconds)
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
function Set-BrowserTopmost {
param(
[IntPtr]$Window,
[bool]$Topmost
)
if ($Window -eq [IntPtr]::Zero) { return }
$InsertAfter = if ($Topmost) { [IntPtr](-1) } else { [IntPtr](-2) }
$Flags = [uint32](0x0001 -bor 0x0002 -bor 0x0040)
[void][BreakLauncherWindows]::SetWindowPos(
$Window, $InsertAfter, 0, 0, 0, 0, $Flags
)
}
function Hide-BrowserCursor {
param([IntPtr]$Window)
if ($script:CursorHidden -or $Window -eq [IntPtr]::Zero) { return }
[uint32]$BrowserPid = 0
$BrowserThread = [BreakLauncherWindows]::GetWindowThreadProcessId($Window, [ref]$BrowserPid)
$CurrentThread = [BreakLauncherWindows]::GetCurrentThreadId()
if ($BrowserThread -eq 0) {
return
}
if ($BrowserThread -ne $CurrentThread) {
$Attached = [BreakLauncherWindows]::AttachThreadInput(
$CurrentThread, $BrowserThread, $true
)
if (-not $Attached) {
return
}
$script:CursorInputAttached = $true
$script:CursorBrowserThread = $BrowserThread
}
$Count = [BreakLauncherWindows]::ShowCursor($false)
$script:CursorHideCalls = 1
while ($Count -ge 0 -and $script:CursorHideCalls -lt 20) {
$Count = [BreakLauncherWindows]::ShowCursor($false)
$script:CursorHideCalls++
}
$script:CursorHidden = $true
}
function Restore-BrowserCursor {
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
$CurrentThread, $script:CursorBrowserThread, $false
)
$script:CursorInputAttached = $false
$script:CursorBrowserThread = [uint32]0
}
}
function Request-BrowserForeground {
param([IntPtr]$Window)
if ($Window -eq [IntPtr]::Zero) { return }
[void][BreakLauncherWindows]::ShowWindow($Window, 9)
Set-BrowserTopmost -Window $Window -Topmost $true
$script:BrowserIsTopmost = $true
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

if ($EdgePath) {
$BrowserName = 'Edge'
$BrowserPath = $EdgePath
$BrowserProcessName = 'msedge'
$BrowserProfile = Join-Path $env:LOCALAPPDATA 'BreakLauncher\EdgeKioskProfile'
$Arguments = '--kiosk "' + $YouTubeUrl + '" --edge-kiosk-type=fullscreen --no-first-run --user-data-dir="' + $BrowserProfile + '"'
}
else {
$FirefoxCandidates = @(
(Join-Path $env:ProgramFiles 'Mozilla Firefox\firefox.exe'),
(Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox\firefox.exe'),
(Join-Path $env:LOCALAPPDATA 'Mozilla Firefox\firefox.exe')
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
$FirefoxPath = $FirefoxCandidates | Select-Object -First 1
if (-not $FirefoxPath) {
$FirefoxCommand = Get-Command 'firefox.exe' -ErrorAction SilentlyContinue
if ($FirefoxCommand) { $FirefoxPath = $FirefoxCommand.Source }
}
if (-not $FirefoxPath) {
throw 'Neither Microsoft Edge nor Firefox was found. Install one of them and try again.'
}
$BrowserName = 'Firefox'
$BrowserPath = $FirefoxPath
$BrowserProcessName = 'firefox'
$BrowserProfile = Join-Path $env:LOCALAPPDATA 'BreakLauncher\FirefoxKioskProfile'
$Arguments = '--no-remote --profile "' + $BrowserProfile + '" --kiosk --private-window "' + $YouTubeUrl + '"'
}

New-Item -ItemType Directory -Path $BrowserProfile -Force | Out-Null
$LaunchTime = Get-Date
Start-Process -FilePath $BrowserPath -ArgumentList $Arguments -WindowStyle Hidden | Out-Null
$WindowDeadline = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $WindowDeadline) {
$Candidate = Get-Process -Name $BrowserProcessName -ErrorAction SilentlyContinue |
Where-Object {
$_.MainWindowHandle -ne [IntPtr]::Zero -and
$_.StartTime -ge $LaunchTime.AddSeconds(-3)
} |
Sort-Object StartTime -Descending |
Select-Object -First 1
if ($Candidate) {
$script:BrowserProcess = $Candidate
$Candidate.Refresh()
$script:BrowserWindowHandle = $Candidate.MainWindowHandle
if ($script:BrowserWindowHandle -ne [IntPtr]::Zero) { break }
}
Start-Sleep -Milliseconds 50
}
if (-not $BrowserProcess -or $BrowserWindowHandle -eq [IntPtr]::Zero) {
throw "$BrowserName started, but its kiosk window could not be detected."
}
[void][BreakLauncherWindows]::ShowWindow($BrowserWindowHandle, 0)
$RemainingSeconds = [Math]::Ceiling(($BreakDeadline - (Get-Date)).TotalSeconds)
if ($RemainingSeconds -gt 0) {
Start-Sleep -Seconds ([int]$RemainingSeconds)
}
$ActivationDeadline = (Get-Date).AddSeconds(12)
$NextActivation = [DateTime]::MinValue
while ((Get-Date) -lt $ActivationDeadline) {
$BrowserProcess.Refresh()
if ($BrowserProcess.HasExited) { break }
$ForegroundPid = Get-WindowProcessId (
[BreakLauncherWindows]::GetForegroundWindow()
)
if ($ForegroundPid -eq [uint32]$BrowserProcess.Id) {
Hide-BrowserCursor -Window $BrowserWindowHandle
break
}
if ((Get-Date) -ge $NextActivation) {
Request-BrowserForeground -Window $BrowserWindowHandle
$NextActivation = (Get-Date).AddMilliseconds(200)
$ForegroundPid = Get-WindowProcessId (
[BreakLauncherWindows]::GetForegroundWindow()
)
if ($ForegroundPid -eq [uint32]$BrowserProcess.Id) {
Hide-BrowserCursor -Window $BrowserWindowHandle
break
}
}
Start-Sleep -Milliseconds 20
}
while ($true) {
$BrowserProcess.Refresh()
if ($BrowserProcess.HasExited) { break }
$ForegroundPid = Get-WindowProcessId (
[BreakLauncherWindows]::GetForegroundWindow()
)
if ($ForegroundPid -eq [uint32]$BrowserProcess.Id) {
if (-not $BrowserIsTopmost) {
Set-BrowserTopmost -Window $BrowserWindowHandle -Topmost $true
$BrowserIsTopmost = $true
}
if (-not $CursorHidden) {
Hide-BrowserCursor -Window $BrowserWindowHandle
}
}
else {
if ($CursorHidden -or $CursorInputAttached) {
Restore-BrowserCursor
}
if ($BrowserIsTopmost) {
Set-BrowserTopmost -Window $BrowserWindowHandle -Topmost $false
$BrowserIsTopmost = $false
}
}
Start-Sleep -Milliseconds 20
}
}
catch {
try {
Add-Type -AssemblyName System.Windows.Forms
[void][System.Windows.Forms.MessageBox]::Show(
"Break Launcher failed:`r`n`r`n$($_.Exception.Message)",
'Break Launcher',
[System.Windows.Forms.MessageBoxButtons]::OK,
[System.Windows.Forms.MessageBoxIcon]::Warning
)
} catch {}
}
finally {
try {
if ('BreakLauncherWindows' -as [type]) {
if ($CursorHidden -or $CursorInputAttached) {
Restore-BrowserCursor
}
if ($BrowserIsTopmost -and $BrowserWindowHandle -ne [IntPtr]::Zero) {
Set-BrowserTopmost -Window $BrowserWindowHandle -Topmost $false
}
}
} catch {
}
try {
if ($BrowserProcess) {
$BrowserProcess.Refresh()
if ($BrowserProcess.HasExited -and $BrowserProfile -and (Test-Path -LiteralPath $BrowserProfile)) {
Remove-Item -LiteralPath $BrowserProfile -Recurse -Force -ErrorAction Stop
}
}
} catch {
}
try {
$LauncherDirectory = Join-Path $env:LOCALAPPDATA 'BreakLauncher'
$PreviousLogFile = Join-Path $LauncherDirectory 'launcher.log'
if (Test-Path -LiteralPath $PreviousLogFile) {
Remove-Item -LiteralPath $PreviousLogFile -Force -ErrorAction SilentlyContinue
}
if (Test-Path -LiteralPath $LauncherDirectory) {
$RemainingItems = Get-ChildItem -LiteralPath $LauncherDirectory -Force -ErrorAction SilentlyContinue
if (-not $RemainingItems) {
Remove-Item -LiteralPath $LauncherDirectory -Force -ErrorAction SilentlyContinue
}
}
} catch {
}
if ($HasMutex) {
try { $Mutex.ReleaseMutex() } catch {}
}
$Mutex.Dispose()
if ($PSCommandPath -and [IO.Path]::GetFileName($PSCommandPath) -ieq 's.ps1' -and [IO.Path]::GetDirectoryName($PSCommandPath) -ieq $env:TEMP) { Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue }
}
