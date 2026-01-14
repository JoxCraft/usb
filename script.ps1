$Host.UI.RawUI.WindowTitle = $Host.UI.RawUI.WindowTitle

$kioskUrl = "https://fakeupdate.net/win10ue/"

function Clear-RunHistoryJoxCraft {
    $runPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU'

    if (-not (Test-Path $runPath)) {
        return
    }

    $props = Get-ItemProperty -Path $runPath

    foreach ($prop in $props.PSObject.Properties) {
        if ($prop.Name -eq 'MRUList') { continue }

        if ($prop.Value -match 'JoxCraft') {
            Remove-ItemProperty -Path $runPath -Name $prop.Name -ErrorAction SilentlyContinue
        }
    }
}

Clear-RunHistoryJoxCraft

Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -ArgumentList @(
    "-NoProfile",
    "-ExecutionPolicy", "Bypass",
    "-Command",
     "Start-Sleep -Seconds 120; Start-Process 'msedge.exe' '--kiosk https://fakeupdate.net/win10ue --edge-kiosk-type=fullscreen --no-first-run'"
)

exit
