# Night Shift export. Every 10 minutes (Task Scheduler, set up by install.ps1) this copies the trade log to the
# private GitHub repo, keeping only what the daily Story needs: time, market, side, prices, size, risk, result,
# best and worst R, and the setup score. The account name becomes A1, A2, ... and nothing else leaves this machine.
# Settings (config.json) and the encrypted token (token.bin) sit next to this file. Windows PowerShell 5.1 or later.
param([string]$TestIn = '', [string]$TestOut = '')
$ErrorActionPreference = 'Stop'

function Convert-TradeLog([string]$text) {
    $keep = @(0, 1, 2, 11, 12, 13, 14, 15, 16, 20, 21, 23)
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('time_et,market,event,entry,stop,target,contracts,risk_usd,pnl_usd,best_r,worst_r,score,side,acct')
    $alias = @{}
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

if ($TestIn) {
    [IO.File]::WriteAllText($TestOut, (Convert-TradeLog ([IO.File]::ReadAllText($TestIn))))
    return
}

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$logFile = Join-Path $dir 'export.log'
function Write-Log([string]$m) {
    if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 200KB) { $tail = Get-Content $logFile -Tail 200; Set-Content -Path $logFile -Value $tail }
    Add-Content -Path $logFile -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $m)
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Add-Type -AssemblyName System.Security
    $cfg = Get-Content (Join-Path $dir 'config.json') -Raw | ConvertFrom-Json
    $enc = [IO.File]::ReadAllBytes((Join-Path $dir 'token.bin'))
    $token = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect(
        $enc, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine))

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
    $state | ConvertTo-Json | Set-Content $stateFile
}
catch {
    Write-Log ('error: ' + $_.Exception.Message)
    exit 1
}
