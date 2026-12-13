# Night Shift export. Every 10 minutes (Task Scheduler, set up by install.ps1) this copies the trade log to the
# private GitHub repo, keeping only what the daily Story needs: time, market, side, prices, size, risk, result,
# best and worst R, and the setup score. The account name becomes A1, A2, ...
# The second bot's trade log (scalp\scalp_trades.csv next to the first one's) goes the same way: time, market, side,
# size, prices, result and R, picked by column name; an account on a practice connection is marked SIM.
# It also sends the bot's candle files and fill log (1-minute market prices and the bot's fill prices, for the trade
# charts in the videos; see "the candle files" below). Nothing else leaves this machine.
# Settings (config.json) and the encrypted token (token.bin) sit next to this file. Windows PowerShell 5.1 or later.
# For testing: -DryDir <folder> -DrySource <a trades.csv> runs everything without GitHub, the token or the real
# settings: what would be sent is written under <folder>\sent, and the state files are kept in <folder>.
param([string]$TestIn = '', [string]$TestOut = '', [string]$TestScalpIn = '', [string]$DryDir = '', [string]$DrySource = '')
$ErrorActionPreference = 'Stop'
$script:acctAlias = @{}

function Convert-TradeLog([string]$text) {
    $keep = @(0, 1, 2, 11, 12, 13, 14, 15, 16, 20, 21, 23)
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('time_et,market,event,entry,stop,target,contracts,risk_usd,pnl_usd,best_r,worst_r,score,side,acct')
    $alias = $script:acctAlias
    foreach ($line in ($text -split "`r?`n")) {
        if ($line.Length -eq 0 -or $line.StartsWith('time_et')) { continue }
        $f = $line.Split(',')
        if ($f.Length -lt 17) { continue }
        if ($f[2] -ne 'entry' -and $f[2] -ne 'exit') { continue }
        $vals = New-Object System.Collections.Generic.List[string]
        foreach ($i in $keep) { if ($i -lt $f.Length) { $vals.Add($f[$i].Trim()) } else { $vals.Add('') } }
        if ($f[3] -match 'short') { $vals.Add('short') } else { $vals.Add('long') }
        $acct = ''
        if ($f.Length -ge 25 -and $f[24].Trim().Length -gt 0) {
            $a = $f[24].Trim()
            if (-not $alias.ContainsKey($a)) { $alias[$a] = 'A' + ($alias.Count + 1) }
            $acct = $alias[$a]
        }
        $vals.Add($acct)
        $out.Add(($vals -join ','))
    }
    return (($out -join "`n") + "`n")
}

# the second bot's log: the columns are found by their names in its first line, so added columns don't matter
function Convert-ScalpLog([string]$text) {
    $want = @('time_et', 'event', 'id', 'market', 'session', 'trade_no', 'side', 'qty', 'entry', 'stop', 'target',
              'exit_time', 'exit_price', 'how', 'pnl_usd', 'fees_usd', 'r_multiple')
    $lines = $text -split "`r?`n"
    if ($lines.Length -lt 1 -or -not $lines[0].StartsWith('time_et')) { return '' }
    $names = $lines[0].Split(',')
    $idx = @{}
    for ($i = 0; $i -lt $names.Length; $i++) { $idx[$names[$i].Trim()] = $i }
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add((($want -join ',') + ',acct'))
    for ($n = 1; $n -lt $lines.Length; $n++) {
        $line = $lines[$n]
        if ($line.Length -eq 0) { continue }
        $f = $line.Split(',')
        $vals = New-Object System.Collections.Generic.List[string]
        foreach ($w in $want) {
            if ($idx.ContainsKey($w) -and $idx[$w] -lt $f.Length) { $vals.Add($f[$idx[$w]].Trim()) } else { $vals.Add('') }
        }
        $acct = ''
        if ($idx.ContainsKey('account') -and $idx['account'] -lt $f.Length -and $f[$idx['account']].Trim().Length -gt 0) {
            $a = $f[$idx['account']].Trim()
            if ($a -match '^(Sim|Playback)') { $acct = 'SIM' }
            else {
                if (-not $script:acctAlias.ContainsKey($a)) { $script:acctAlias[$a] = 'A' + ($script:acctAlias.Count + 1) }
                $acct = $script:acctAlias[$a]
            }
        }
        $vals.Add($acct)
        $out.Add(($vals -join ','))
    }
    return (($out -join "`n") + "`n")
}

if ($TestIn) {
    [IO.File]::WriteAllText($TestOut, (Convert-TradeLog ([IO.File]::ReadAllText($TestIn))))
    return
}
if ($TestScalpIn) {
    [IO.File]::WriteAllText($TestOut, (Convert-ScalpLog ([IO.File]::ReadAllText($TestScalpIn))))
    return
}

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($DryDir) {
    $dir = $DryDir
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}
$logFile = Join-Path $dir 'export.log'
function Write-Log([string]$m) {
    if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 200KB) { $tail = Get-Content $logFile -Tail 200; Set-Content -Path $logFile -Value $tail }
    Add-Content -Path $logFile -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $m)
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Add-Type -AssemblyName System.Security
    if ($DryDir) {
        $cfg = [pscustomobject]@{ source = $DrySource; repo = 'dry/run' }
        $token = ''
    }
    else {
        $cfg = Get-Content (Join-Path $dir 'config.json') -Raw | ConvertFrom-Json
        $enc = [IO.File]::ReadAllBytes((Join-Path $dir 'token.bin'))
        $token = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect(
            $enc, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine))
    }

    # read the log even while the platform has it open
    $fs = [IO.File]::Open($cfg.source, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { $text = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    $csv = Convert-TradeLog $text

    $hasher = [Security.Cryptography.SHA256]::Create()
    $hash = [BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($csv))).Replace('-', '')
    $stateFile = Join-Path $dir 'state.json'
    if (Test-Path $stateFile) { $state = Get-Content $stateFile -Raw | ConvertFrom-Json }
    else { $state = [pscustomobject]@{ hash = ''; beat = 0 } }

    $headers = @{ Authorization = "Bearer $token" }
    function Send-File([string]$path, [string]$content, [string]$message) {
        if ($DryDir) {
            $target = Join-Path (Join-Path $DryDir 'sent') $path.Replace('/', '\')
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
            [IO.File]::WriteAllText($target, $content)
            return
        }
        $url = "https://api.github.com/repos/$($cfg.repo)/contents/$path"
        $body = @{ message = $message; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($content)) }
        try { $body.sha = (Invoke-RestMethod -Uri $url -Headers $headers -UserAgent 'night-shift-export' -Method Get).sha }
        catch { if ([int]$_.Exception.Response.StatusCode -ne 404) { throw } }
        Invoke-RestMethod -Uri $url -Headers $headers -UserAgent 'night-shift-export' -Method Put `
            -Body ($body | ConvertTo-Json -Compress) -ContentType 'application/json' | Out-Null
    }

    $now = [DateTime]::UtcNow
    $changed = $hash -ne $state.hash
    $flag = Join-Path $dir 'beat-now'          # install.ps1 drops this to make the next run send a heartbeat
    $force = Test-Path $flag
    if ($changed) {
        Send-File 'trades.csv' $csv ('trades ' + $now.ToString('yyyy-MM-dd HH:mm') + ' UTC')
        $state.hash = $hash
        Write-Log 'sent trades.csv'
    }
    # a heartbeat about once an hour, so a stopped export shows up
    if ($changed -or $force -or ($now.Ticks - [long]$state.beat) -ge [TimeSpan]::FromMinutes(55).Ticks) {
        Send-File 'sync.txt' ($now.ToString('yyyy-MM-ddTHH:mm:ssZ') + "`n") 'sync'
        $state.beat = $now.Ticks
        Write-Log 'sent heartbeat'
        if ($force) { Remove-Item $flag -ErrorAction SilentlyContinue }
    }
    # the second bot's trade log, once it exists (it is written at that bot's first trade)
    try {
        $scalpFile = Join-Path (Join-Path (Split-Path -Parent $cfg.source) 'scalp') 'scalp_trades.csv'
        if (Test-Path -LiteralPath $scalpFile) {
            $fs = [IO.File]::Open($scalpFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            try { $stext = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
            $scsv = Convert-ScalpLog $stext
            if ($scsv.Length -gt 0) {
                $shash = [BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($scsv))).Replace('-', '')
                if ($shash -ne [string]$state.scalp) {
                    Send-File 'scalp_trades.csv' $scsv ('scalp trades ' + $now.ToString('yyyy-MM-dd HH:mm') + ' UTC')
                    $state | Add-Member -NotePropertyName scalp -NotePropertyValue $shash -Force
                    Write-Log 'sent scalp_trades.csv'
                }
            }
        }
    }
    catch { Write-Log ('scalp: ' + $_.Exception.Message) }
    $state | ConvertTo-Json | Set-Content $stateFile

    # --- the candle files ---------------------------------------------------------------------------------------------
    # The bot (v13.11 and later) writes the 1-minute candles of each contract, one small file a day
    # (bars_<contract>_<yyyyMMdd>.csv), and its fills (fills_<yyyyMM>.csv) next to the trade log, for the trade charts
    # in the videos: market prices and fill prices only, no account name and nothing about how the bot trades. Each
    # file goes to the private repo as it is (candles/<yyyyMM>/<file>; the fill log to candles/<file>) once it has not
    # changed for 20 minutes: at most 50 files a run, the newest first, and a file that changes again at most every
    # 3 hours. Nothing on this machine is changed or deleted here (the bot itself keeps only its last 30 days of candle
    # files). A problem with a candle file is logged and never stops the trade log above; its message also goes to
    # candles/status.txt in the repo, once for each new message, so it can be seen from there.
    $candleError = ''
    try {
        $folder = Split-Path -Parent $cfg.source
        $candleState = Join-Path $dir 'candles.txt'
        $seen = @{}
        if (Test-Path $candleState) {
            foreach ($l in [IO.File]::ReadAllLines($candleState)) {
                $p = $l.Split('|')
                if ($p.Length -eq 4) { $seen[$p[0]] = $l }
            }
        }
        $files = @(Get-ChildItem -LiteralPath $folder -File |
                   Where-Object { $_.Name -match '^(bars_[A-Za-z0-9_-]+_[0-9]{8}|fills_[0-9]{6})[.]csv$' } |
                   Sort-Object LastWriteTimeUtc -Descending)
        $keep = New-Object System.Collections.Generic.List[string]
        $sent = 0
        $failed = 0
        foreach ($f in $files) {
            $sig = [string]$f.Length + '|' + [string]$f.LastWriteTimeUtc.Ticks
            $old = $seen[$f.Name]
            $lastSent = [long]0
            if ($old) {
                $p = $old.Split('|')
                if (($p[1] + '|' + $p[2]) -eq $sig) { $keep.Add($old); continue }
                $lastSent = [long]$p[3]
            }
            $quiet = ($now - $f.LastWriteTimeUtc).TotalMinutes -ge 20
            $rested = ($now.Ticks - $lastSent) -ge [TimeSpan]::FromHours(3).Ticks
            if ((-not $quiet) -or (-not $rested) -or ($sent -ge 50) -or ($failed -ge 3)) {
                if ($old) { $keep.Add($old) }
                continue
            }
            try {
                if ($sent -eq 0) { Write-Host 'Sending candle files (the first time this takes a minute or two)...' }
                $fs = [IO.File]::Open($f.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                try { $data = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
                if ($f.Name.StartsWith('bars_')) { $to = 'candles/' + $f.Name.Substring($f.Name.Length - 12, 6) + '/' + $f.Name }
                else { $to = 'candles/' + $f.Name }
                Send-File $to $data ('candles ' + $f.Name)
                $keep.Add($f.Name + '|' + $sig + '|' + [string]$now.Ticks)
                $sent++
            }
            catch {
                $failed++
                if ($old) { $keep.Add($old) }
                $candleError = $f.Name + ': ' + $_.Exception.Message
                Write-Log ('candles: ' + $candleError)
            }
        }
        [IO.File]::WriteAllText($candleState, (($keep -join "`n") + "`n"))
        if ($sent -gt 0) {
            Write-Log ('sent ' + $sent + ' candle file(s)')
            Write-Host ('Sent ' + $sent + ' candle file(s).')
        }
    }
    catch {
        $candleError = $_.Exception.Message
        Write-Log ('candles: ' + $candleError)
    }
    if ($candleError) {
        try {
            $noteFile = Join-Path $dir 'candles-error.txt'
            $lastNote = ''
            if (Test-Path $noteFile) { $lastNote = [IO.File]::ReadAllText($noteFile) }
            if ($lastNote -ne $candleError) {
                Send-File 'candles/status.txt' ($now.ToString('yyyy-MM-ddTHH:mm:ssZ') + ' ' + $candleError + "`n") 'candles status'
                [IO.File]::WriteAllText($noteFile, $candleError)
            }
        }
        catch { Write-Log ('candles: could not send the status: ' + $_.Exception.Message) }
    }
}
catch {
    Write-Log ('error: ' + $_.Exception.Message)
    exit 1
}
