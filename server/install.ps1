# Night Shift export: setup on the trading server. Paste this one line into PowerShell (it opens an administrator window itself):
#   [Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/ezereze/night-shift-cards/main/server/install.ps1 | iex
# A first install asks you to copy your GitHub token (it reads it from the clipboard); a re-run reuses the saved one.
# It needs an administrator window for the background job; started from a normal window, it opens one (click Yes).
# It finds the bot's trade log, keeps the token encrypted on this machine, sends the trades once, schedules that send
# every 10 minutes, then starts the scheduled job once and waits until it has really sent: "Done" means it works.
# The same job sends the bot's candle files and fill log (1-minute market prices and fill prices, for the trade charts
# in the videos) once the bot writes them: about 50 files every 10 minutes until it has caught up, then each day's.
# It never touches the bot or the trading platform.
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Security
$owner = 'ezereze'
$taskName = 'NightShiftExport'
$dir = Join-Path $env:LOCALAPPDATA 'NightShiftExport'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$log = Join-Path $dir 'export.log'
$tokenFile = Join-Path $dir 'token.bin'
$scope = [Security.Cryptography.DataProtectionScope]::LocalMachine
Write-Host ''
Write-Host 'Night Shift export: setup' -ForegroundColor Cyan

function Install-Export {
    # 1. the bot's trade log (the newest trades.csv under Documents)
    $docs = [Environment]::GetFolderPath('MyDocuments')
    Write-Host 'Looking for the trade log...'
    $found = @(Get-ChildItem -Path $docs -Recurse -Filter 'trades.csv' -File -ErrorAction SilentlyContinue |
               Sort-Object LastWriteTime -Descending)
    if ($found.Count -ge 1) { $src = $found[0].FullName }
    else { $src = (Read-Host 'Could not find trades.csv. Paste its full path').Trim().Trim('"') }
    if (-not (Test-Path -LiteralPath $src)) { throw "No file at $src" }
    Write-Host "Trade log: $src"

    # 2. the GitHub token: the one saved last time if there is one, otherwise read from the clipboard
    $tokenRx = '^(github_pat_|ghp_)\w{20,}$'
    $plain = ''
    if ($env:NS_TOKEN) { $plain = $env:NS_TOKEN.Trim(); Remove-Item Env:NS_TOKEN }
    if ($plain -notmatch $tokenRx -and (Test-Path $tokenFile)) {
        try { $plain = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($tokenFile), $null, $scope)) }
        catch { $plain = '' }
        if ($plain -match $tokenRx) { Write-Host 'Using the GitHub token saved last time.' }
    }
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
    [IO.File]::WriteAllBytes($tokenFile, [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($plain), $null, $scope))
    $plain = $null

    # 3. settings and the export script
    [pscustomobject]@{ source = $src; repo = "$owner/night-shift-data" } | ConvertTo-Json |
        Set-Content -Path (Join-Path $dir 'config.json') -Encoding UTF8
    $code = Invoke-RestMethod "https://raw.githubusercontent.com/$owner/night-shift-cards/main/server/export.ps1"
    $ps1 = Join-Path $dir 'export.ps1'
    # a working export is never replaced by a script that does not read cleanly
    $parseTokens = $null
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput([string]$code, [ref]$parseTokens, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count -gt 0) {
        throw ('The new export script did not read cleanly (' + $parseErrors[0].Message + '). Nothing was changed: the export you had keeps running. Send a screenshot of this window.')
    }
    Set-Content -Path $ps1 -Value $code -Encoding UTF8
    Remove-Item (Join-Path $dir 'state.json') -ErrorAction SilentlyContinue

    # 4. one run now, in this window, to check the token and the repo
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1
    if ($LASTEXITCODE -ne 0) {
        Write-Host (Get-Content $log -Tail 1) -ForegroundColor Red
        throw ('The first send failed (reason above), so nothing was scheduled. If it says 401 or 404, the token is wrong or ' +
               'cannot reach night-shift-data: make a new one with access to that repo and Contents set to Read and write, then run the line again.')
    }
    Write-Host 'First send worked: the trades are on GitHub.' -ForegroundColor Green
    $candles = @(Get-ChildItem -LiteralPath (Split-Path -Parent $src) -File -Filter 'bars_*.csv' -ErrorAction SilentlyContinue)
    if ($candles.Count -gt 0) { Write-Host "Candle files found: $($candles.Count). They go up about 50 every 10 minutes, the newest first." }
    else { Write-Host 'No candle files yet: they appear once bot v13.11 is running, and are sent from then on.' -ForegroundColor Yellow }

    # 5. the schedule: every 10 minutes, all day, every day. 'background' runs whether or not you're logged in (needs
    #    admin rights to set up); 'session' runs inside your login through a launcher that opens no window.
    function Register-Export([string]$mode) {
        $trigger = New-ScheduledTaskTrigger -Daily -At '00:00'
        $trigger.Repetition = (New-ScheduledTaskTrigger -Once -At '00:00' -RepetitionInterval (New-TimeSpan -Minutes 10) `
                               -RepetitionDuration (New-TimeSpan -Days 1)).Repetition
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
                    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        if ($mode -eq 'background') {
            $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`""
            $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType S4U
        }
        else {
            $vbs = Join-Path $dir 'run.vbs'
            Set-Content -Path $vbs -Encoding Unicode -Value ('CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ""' + $ps1 + '""", 0, False')
            $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$vbs`""
            $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive
        }
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    }

    # start the scheduled job once and wait (up to 90 s) until it has sent a heartbeat on its own
    function Test-Export {
        $before = if (Test-Path $log) { @(Get-Content $log).Count } else { 0 }
        New-Item -ItemType File -Force -Path (Join-Path $dir 'beat-now') | Out-Null
        Start-ScheduledTask -TaskName $taskName
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Seconds 3
            $new = if (Test-Path $log) { @(Get-Content $log | Select-Object -Skip $before) } else { @() }
            if ($new -match 'sent heartbeat') { return $true }
            if ($new -match 'error:') { Write-Host (($new -match 'error:') | Select-Object -Last 1) -ForegroundColor Red; return $false }
        }
        Write-Host 'The scheduled job did not send anything within 90 seconds.' -ForegroundColor Red
        return $false
    }

    $works = $false
    foreach ($mode in 'background', 'session') {
        try { Register-Export $mode }
        catch { Write-Host "Could not schedule it the $mode way: $($_.Exception.Message)" -ForegroundColor Yellow; continue }
        Write-Host "Testing the scheduled job ($mode)..."
        try { $ok = Test-Export } catch { Write-Host "It would not start: $($_.Exception.Message)" -ForegroundColor Yellow; $ok = $false }
        if ($ok) { $works = $true; break }
    }
    if ($works) {
        Write-Host 'Done: the scheduled job sent the trades on its own, and it repeats every 10 minutes. You can close this window.' -ForegroundColor Green
    }
    else {
        Write-Host 'The scheduled job did not work. Send a screenshot of this window.' -ForegroundColor Red
        Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue | Format-List LastRunTime, LastTaskResult, NextRunTime
    }
}

$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if ($elevated) { Install-Export }
else {
    # the job has to run in the background (logged in or not), and Windows only allows setting that up as administrator
    Write-Host ''
    Write-Host 'This needs an administrator window. Click Yes on the prompt, and the setup carries on in the new window.' -ForegroundColor Yellow
    $line = "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/$owner/night-shift-cards/main/server/install.ps1 | iex"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($line))
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoExit -NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc"
}
