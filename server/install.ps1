# Night Shift export: one-time setup on the trading server. Paste this one line into PowerShell (no admin needed):
#   [Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/ezereze/night-shift-cards/main/server/install.ps1 | iex
# Copy your GitHub token first: the setup reads it from the clipboard when it asks. It finds the bot's trade log, keeps
# the token encrypted on this machine, sends the trades once to check everything works, then repeats that every
# 10 minutes in the background. It never touches the bot or the trading platform.
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Security
$owner = 'ezereze'
$dir = Join-Path $env:LOCALAPPDATA 'NightShiftExport'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Write-Host ''
Write-Host 'Night Shift export: one-time setup' -ForegroundColor Cyan

# 1. the bot's trade log (the newest trades.csv under Documents)
$docs = [Environment]::GetFolderPath('MyDocuments')
Write-Host 'Looking for the trade log...'
$found = @(Get-ChildItem -Path $docs -Recurse -Filter 'trades.csv' -File -ErrorAction SilentlyContinue |
           Sort-Object LastWriteTime -Descending)
if ($found.Count -ge 1) { $src = $found[0].FullName }
else { $src = (Read-Host 'Could not find trades.csv. Paste its full path').Trim().Trim('"') }
if (-not (Test-Path -LiteralPath $src)) { throw "No file at $src" }
Write-Host "Trade log: $src"

# 2. the GitHub token, kept encrypted on this machine only. It is read straight from the clipboard (no pasting
#    into a hidden prompt), and the clipboard is cleared afterwards.
$tokenRx = '^(github_pat_|ghp_)\w{20,}$'
$plain = ''
if ($env:NS_TOKEN) { $plain = $env:NS_TOKEN.Trim(); Remove-Item Env:NS_TOKEN }
if ($plain -notmatch $tokenRx) {
    Write-Host 'Copy the GitHub token (it starts with github_pat_), then press Enter here.' -ForegroundColor Yellow
    [void](Read-Host)
    try { $plain = ([string](Get-Clipboard -Raw)).Trim() } catch { $plain = '' }
    if ($plain -match $tokenRx) {
        Write-Host 'Got the token from the clipboard.'
        try { Set-Clipboard -Value ' ' } catch { }
    }
    else {
        Write-Host 'No token on the clipboard. Right-click to paste it below (it stays hidden), then press Enter.'
        $sec = Read-Host 'GitHub token' -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr).Trim() }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
}
if ($plain -notmatch $tokenRx) { throw 'That does not look like a GitHub token (it starts with github_pat_). Copy it again and run the line again.' }
$bytes = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($plain), $null,
         [Security.Cryptography.DataProtectionScope]::LocalMachine)
[IO.File]::WriteAllBytes((Join-Path $dir 'token.bin'), $bytes)
$plain = $null

# 3. settings and the export script
[pscustomobject]@{ source = $src; repo = "$owner/night-shift-data" } | ConvertTo-Json |
    Set-Content -Path (Join-Path $dir 'config.json') -Encoding UTF8
$code = Invoke-RestMethod "https://raw.githubusercontent.com/$owner/night-shift-cards/main/server/export.ps1"
$ps1 = Join-Path $dir 'export.ps1'
Set-Content -Path $ps1 -Value $code -Encoding UTF8
Remove-Item (Join-Path $dir 'state.json') -ErrorAction SilentlyContinue

# 4. one run now, to check the token and the repo
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1
if ($LASTEXITCODE -ne 0) {
    Write-Host (Get-Content (Join-Path $dir 'export.log') -Tail 1) -ForegroundColor Red
    throw ('The first send failed (reason above), so nothing was scheduled. If it says 401 or 404, the token is wrong or ' +
           'cannot reach night-shift-data: make a new one with access to that repo and Contents set to Read and write, then run the line again.')
}
Write-Host 'First send worked: the trades are on GitHub.' -ForegroundColor Green

# 5. every 10 minutes from now on, in the background
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 10)
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
try {
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`""
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType S4U
    Register-ScheduledTask -TaskName 'NightShiftExport' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
}
catch {
    # without admin rights: run inside this login instead, through a launcher that opens no window
    $vbs = Join-Path $dir 'run.vbs'
    Set-Content -Path $vbs -Encoding Unicode -Value ('CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ""' + $ps1 + '""", 0, False')
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$vbs`""
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive
    Register-ScheduledTask -TaskName 'NightShiftExport' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
}
Write-Host 'Done. Your trades now sync to GitHub every 10 minutes. You can close this window.' -ForegroundColor Green
