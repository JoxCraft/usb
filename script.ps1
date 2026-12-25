$Host.UI.RawUI.WindowTitle = $Host.UI.RawUI.WindowTitle

$kioskUrl = "https://fakeupdate.net/win10ue/"

Write-Host 'This will open a simulated Windows update page in Microsoft Edge full-screen kiosk mode.' -ForegroundColor Yellow
Write-Host 'It is not a real Windows update.' -ForegroundColor Yellow
Write-Host 'Opening in 10 seconds.'

function Clear-RunHistoryJoxCraft {
    $runPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU'

    if (-not (Test-Path -LiteralPath $runPath)) {
        return
    }

    $props = Get-ItemProperty -LiteralPath $runPath
    $removedNames = @()

    foreach ($prop in $props.PSObject.Properties) {
        # Only process actual RunMRU entry values, not registry metadata.
        if ($prop.Name -match '^[a-z]$' -and [string]$prop.Value -match 'JoxCraft') {
            Remove-ItemProperty -LiteralPath $runPath -Name $prop.Name -ErrorAction SilentlyContinue
            $removedNames += $prop.Name
        }
    }

    # Remove deleted entry letters from MRUList so the history remains consistent.
    if ($removedNames.Count -gt 0 -and $props.MRUList) {
        $updatedMruList = -join (
            $props.MRUList.ToCharArray() |
                Where-Object { $removedNames -notcontains [string]$_ }
        )

        Set-ItemProperty -LiteralPath $runPath -Name 'MRUList' -Value $updatedMruList -ErrorAction SilentlyContinue
    }
}

Clear-RunHistoryJoxCraft

# Keep the original hidden PowerShell process and 10-second delayed Edge launch.
# EncodedCommand avoids nested-quote/argument parsing problems.
$childCommand = @"
Start-Sleep -Seconds 10
Start-Process -FilePath 'msedge.exe' -ArgumentList @('--kiosk', '$kioskUrl', '--edge-kiosk-type=fullscreen', '--no-first-run')
"@

$encodedCommand = [Convert]::ToBase64String(
    [Text.Encoding]::Unicode.GetBytes($childCommand)
)

Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -ArgumentList @(
    "-NoProfile",
    "-ExecutionPolicy", "Bypass",
    "-EncodedCommand", $encodedCommand
)

pause
