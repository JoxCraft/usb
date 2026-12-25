# Simulated update launcher
$Host.UI.RawUI.WindowTitle = 'Simulated Update Launcher'

$kioskUrl = 'https://fakeupdate.net/win10ue/'

function Clear-RunHistoryJoxCraft {
    $runPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU'

    if (-not (Test-Path -LiteralPath $runPath)) {
        return
    }

    $props = Get-ItemProperty -LiteralPath $runPath
    $removedNames = @()

    foreach ($prop in $props.PSObject.Properties) {
        # RunMRU entries are single-letter values; ignore registry metadata.
        if ($prop.Name -match '^[a-z]$' -and [string]$prop.Value -match 'JoxCraft') {
            Remove-ItemProperty -LiteralPath $runPath -Name $prop.Name -ErrorAction SilentlyContinue
            $removedNames += $prop.Name
        }
    }

    # Keep MRUList consistent with the entries that were removed.
    if ($removedNames.Count -gt 0 -and $props.MRUList) {
        $updatedMruList = -join (
            $props.MRUList.ToCharArray() |
                Where-Object { $removedNames -notcontains [string]$_ }
        )

        Set-ItemProperty -LiteralPath $runPath -Name 'MRUList' -Value $updatedMruList -ErrorAction SilentlyContinue
    }
}

Write-Host 'This will open a simulated Windows update page in Microsoft Edge full-screen kiosk mode.' -ForegroundColor Yellow
Write-Host 'It is not a real Windows update.' -ForegroundColor Yellow
Write-Host 'Opening in 10 seconds. Close this window or press Ctrl+C to cancel.'
Write-Host ''

try {
    Clear-RunHistoryJoxCraft
}
catch {
    Write-Warning "Could not clean the matching Run history entries: $($_.Exception.Message)"
}

for ($seconds = 10; $seconds -ge 1; $seconds--) {
    Write-Host "`rOpening in $seconds seconds..." -NoNewline
    Start-Sleep -Seconds 1
}

Write-Host ''

try {
    Start-Process -FilePath 'msedge.exe' -ArgumentList @(
        '--kiosk',
        $kioskUrl,
        '--edge-kiosk-type=fullscreen',
        '--no-first-run'
    )
}
catch {
    Write-Error "Could not start Microsoft Edge. Make sure Edge is installed. Details: $($_.Exception.Message)"
    exit 1
}

Read-Host 'Press Enter to close this window' | Out-Null
