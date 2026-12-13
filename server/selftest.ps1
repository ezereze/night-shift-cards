# Night Shift export: self-test and update, for the trading server. It fetches the export script, runs it in dry mode
# (no GitHub, no token) on made-up files and then on the real folder, and only if every check passes puts it in place
# of the running export (the old one is kept as export.prev.ps1 and comes back if the first real run fails).
# It needs no administrator window: the scheduled job stays as it is and simply runs the new file.
$ErrorActionPreference = 'Stop'
$t = Join-Path $env:TEMP 'nsdry'
$rep = New-Object System.Collections.Generic.List[string]
function Say([string]$m) { $rep.Add($m); Write-Host $m }
function Read-Shared([string]$p) {
    $fs = [IO.File]::Open($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { return (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
}
function Sha([string]$p) { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Tree([string]$d) {
    $s = Join-Path $d 'sent'
    if (-not (Test-Path -LiteralPath $s)) { return @() }
    $s = (Get-Item -LiteralPath $s).FullName          # the temp folder can be given in its short form
    return @(Get-ChildItem -LiteralPath $s -Recurse -File | ForEach-Object { $_.FullName.Substring($s.Length + 1) } | Sort-Object)
}
function LogLines([string]$d) {
    $l = Join-Path $d 'export.log'
    if (Test-Path -LiteralPath $l) { return @(Get-Content -LiteralPath $l | ForEach-Object { if ($_.Length -gt 21) { $_.Substring(21) } else { $_ } }) } else { return @() }
}
try {
    Clear-Host
    New-Item -ItemType Directory -Force -Path $t | Out-Null
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $adm = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Say ('0 PowerShell ' + $PSVersionTable.PSVersion.ToString() + ', administrator window: ' + $adm + ', UTC ' + [DateTime]::UtcNow.ToString('HH:mm:ss'))
    $ps1 = Join-Path $t 'export.ps1'
    (New-Object Net.WebClient).DownloadFile('https://raw.githubusercontent.com/ezereze/night-shift-cards/b5ef47a04836197e53aa8aa4c66e2df7f72bea38/server/export.ps1', $ps1)
    $md5 = (Get-FileHash -LiteralPath $ps1 -Algorithm MD5).Hash
    $same = $md5 -eq 'C0B7A54719D51078C163252B0B3D80D5'
    Say ('1 script ' + (Get-Item -LiteralPath $ps1).Length + ' bytes, md5 as pushed: ' + $same)
    $tk = $null; $er = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($ps1, [ref]$tk, [ref]$er)
    $ne = @($er).Count
    $first = ''
    if ($ne -gt 0) { $first = ' first: ' + $er[0].Message + ' (line ' + $er[0].Extent.StartLineNumber + ')' }
    Say ('2 parse errors: ' + $ne + $first)

    $inst = Join-Path $env:LOCALAPPDATA 'NightShiftExport'
    $real = Split-Path -Parent (Get-Content -LiteralPath (Join-Path $inst 'config.json') -Raw | ConvertFrom-Json).source
    foreach ($d in 'in', 'out', 'out2') {
        $p = Join-Path $t $d
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
    $in = Join-Path $t 'in'
    New-Item -ItemType Directory -Force -Path (Join-Path $in 'scalp') | Out-Null
    [IO.File]::WriteAllText((Join-Path $in 'trades.csv'), (Read-Shared (Join-Path $real 'trades.csv')))

    $names = @('time_et', 'event', 'id', 'market', 'session', 'trade_no', 'side', 'qty', 'entry', 'stop', 'target') + @(1..19 | ForEach-Object { 'x' + $_ }) +
             @('exit_time', 'exit_price', 'how', 'pnl_usd', 'x20', 'fees_usd', 'x21', 'x22', 'x23', 'x24', 'r_multiple') + @(25..35 | ForEach-Object { 'x' + $_ }) + @('account')
    $hdr = $names -join ','
    $want = 'time_et,event,id,market,session,trade_no,side,qty,entry,stop,target,exit_time,exit_price,how,pnl_usd,fees_usd,r_multiple,account'.Split(',')
    function Row($h) {
        $v = New-Object System.Collections.Generic.List[string]
        foreach ($n in $names) {
            if ($h.ContainsKey($n)) { $v.Add([string]$h[$n]) }
            elseif ($want -contains $n) { $v.Add('') }
            else { $v.Add('LEAK') }
        }
        return ($v -join ',')
    }
    $r1 = Row @{ time_et = '2026-12-14 09:50:01'; event = 'entry'; id = 'T1'; market = 'MNQ'; session = 'NY'; trade_no = '1'; side = 'long'; qty = '2'; entry = '21000.25'; stop = '20990.25'; target = '21020.25'; account = 'Sim101' }
    $r2 = Row @{ time_et = '2026-12-14 09:58:30'; event = 'exit'; id = 'T1'; market = 'MNQ'; session = 'NY'; trade_no = '1'; side = 'long'; qty = '2'; entry = '21000.25'; stop = '20990.25'; target = '21020.25'; exit_time = '2026-12-14 09:58:30'; exit_price = '21020.25'; how = 'target'; pnl_usd = '80.00'; fees_usd = '2.08'; r_multiple = '2.00'; account = 'Sim101' }
    $r3 = Row @{ time_et = '2026-12-14 10:05:00'; event = 'entry'; id = 'T2'; market = 'MES'; session = 'NY'; trade_no = '2'; side = 'short'; qty = '3'; entry = '6000.50'; stop = '6004.50'; target = '5992.50'; account = 'TESTACCT9' }
    $r4 = Row @{ time_et = '2026-12-14 10:09:12'; event = 'exit'; id = 'T2'; market = 'MES'; session = 'NY'; trade_no = '2'; side = 'short'; qty = '3'; entry = '6000.50'; stop = '6004.50'; target = '5992.50'; exit_time = '2026-12-14 10:09:12'; exit_price = '6004.50'; how = 'stop'; pnl_usd = '-60.00'; fees_usd = '3.12'; r_multiple = '-1.00'; account = 'TESTACCT9' }
    $scalpIn = Join-Path $in 'scalp\scalp_trades.csv'
    [IO.File]::WriteAllText($scalpIn, (($hdr, $r1, $r2, $r3, $r4) -join "`r`n") + "`r`n")

    $bar = "start_et,open,high,low,close,volume`r`n2026-12-11 09:30:00,1,2,0.5,1.5,10`r`n"
    $fill = "time_et,contract,side,qty,price,role`r`n2026-12-11 09:31:02,TEST 03-27,buy,1,1.25,entry`r`n"
    $oldTime = (Get-Date).AddHours(-2)
    function Put([string]$name, [string]$text, [bool]$old) {
        $p = Join-Path $in $name
        [IO.File]::WriteAllText($p, $text)
        if ($old) { (Get-Item -LiteralPath $p).LastWriteTime = $oldTime }
    }
    Put 'bars_TEST_03-27_20261211.csv' $bar $true
    Put 'bars_TEST_03-27_20261130.csv' $bar $true
    Put 'bars_TEST_03-27_20261213.csv' $bar $false
    Put 'fills_202612.csv' $fill $true
    Put 'bars_TEST_03-27_2026121.csv' $bar $true
    Put 'tape_TEST_20261211.csv' $bar $true
    Put 'bars_TE ST_20261211.csv' $bar $true
    Put 'fills_202612.csv.bak' $bar $true
    Put 'nearmiss_TEST_20261211.csv' $bar $true

    $out = Join-Path $t 'out'
    $src = Join-Path $in 'trades.csv'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -DryDir $out -DrySource $src | Out-Null
    $rc = $LASTEXITCODE
    $sent = @(Tree $out)
    $expect = @('candles\202611\bars_TEST_03-27_20261130.csv', 'candles\202612\bars_TEST_03-27_20261211.csv', 'candles\fills_202612.csv', 'scalp_trades.csv', 'sync.txt', 'trades.csv') | Sort-Object
    $g3 = ($rc -eq 0) -and (($sent -join '|') -eq ($expect -join '|'))
    Say ('3 run 1: exit ' + $rc + ', ' + $sent.Count + ' files sent, exactly the expected six: ' + (($sent -join '|') -eq ($expect -join '|')))
    if (($sent -join '|') -ne ($expect -join '|')) { Say ('  sent: ' + ($sent -join ' ; ')) }
    $c1 = (Sha (Join-Path $out 'sent\candles\202612\bars_TEST_03-27_20261211.csv')) -eq (Sha (Join-Path $in 'bars_TEST_03-27_20261211.csv'))
    $c2 = (Sha (Join-Path $out 'sent\candles\fills_202612.csv')) -eq (Sha (Join-Path $in 'fills_202612.csv'))
    Say ('4 candle file and fill log arrive byte for byte: ' + $c1 + ' ' + $c2)
    $sc = [IO.File]::ReadAllText((Join-Path $out 'sent\scalp_trades.csv'))
    $scl = @($sc -split "`n" | Where-Object { $_.Length -gt 0 })
    $g5 = ($scl.Count -eq 5) -and (-not ($sc -match 'LEAK')) -and (-not ($sc -match 'Sim101|TESTACCT9'))
    Say ('5 scalp log: ' + $scl.Count + ' lines, leaked columns: ' + ($sc -match 'LEAK') + ', raw account names: ' + ($sc -match 'Sim101|TESTACCT9'))
    foreach ($l in $scl) { Say ('  ' + $l) }
    $tr = @([IO.File]::ReadAllText((Join-Path $out 'sent\trades.csv')) -split "`n" | Where-Object { $_.Length -gt 0 })
    $accts = @($tr | Select-Object -Skip 1 | ForEach-Object { $_.Split(',')[-1] } | Sort-Object -Unique)
    Say ('6 trades.csv: ' + $tr.Count + ' lines, accounts: ' + ($accts -join ' '))
    $n1 = (LogLines $out).Count
    Say ('7 log after run 1: ' + ((LogLines $out) -join ' / '))

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -DryDir $out -DrySource $src | Out-Null
    $g8 = ($LASTEXITCODE -eq 0) -and ((LogLines $out).Count -eq $n1)
    Say ('8 run 2 (nothing changed) sent nothing: ' + $g8)

    (Get-Item -LiteralPath (Join-Path $in 'bars_TEST_03-27_20261213.csv')).LastWriteTime = $oldTime
    $p11 = Join-Path $in 'bars_TEST_03-27_20261211.csv'
    [IO.File]::AppendAllText($p11, "2026-12-11 09:31:00,1.5,2,1,1.2,7`r`n")
    (Get-Item -LiteralPath $p11).LastWriteTime = $oldTime.AddMinutes(5)
    $r5 = Row @{ time_et = '2026-12-14 10:20:00'; event = 'entry'; id = 'T3'; market = 'MNQ'; session = 'NY'; trade_no = '3'; side = 'short'; qty = '1'; entry = '21010.00'; stop = '21020.00'; target = '20990.00'; account = 'TESTACCT9' }
    [IO.File]::AppendAllText($scalpIn, $r5 + "`r`n")
    $n2 = (LogLines $out).Count
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -DryDir $out -DrySource $src | Out-Null
    $rc = $LASTEXITCODE
    $new = @(LogLines $out | Select-Object -Skip $n2)
    $resent = (Sha (Join-Path $out 'sent\candles\202612\bars_TEST_03-27_20261211.csv')) -eq (Sha $p11)
    $g9 = ($rc -eq 0) -and (Test-Path -LiteralPath (Join-Path $out 'sent\candles\202612\bars_TEST_03-27_20261213.csv')) -and (-not $resent)
    Say ('9 run 3 (one file went quiet, one sent file changed, one new scalp line): exit ' + $rc + ', log: ' + ($new -join ' / '))
    Say ('  the 13 Dec file is now sent: ' + (Test-Path -LiteralPath (Join-Path $out 'sent\candles\202612\bars_TEST_03-27_20261213.csv')) + ', the changed file was sent again inside 3 hours: ' + $resent + ', scalp lines now: ' + @([IO.File]::ReadAllText((Join-Path $out 'sent\scalp_trades.csv')) -split "`n" | Where-Object { $_.Length -gt 0 }).Count)

    $out2 = Join-Path $t 'out2'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -DryDir $out2 -DrySource (Join-Path $real 'trades.csv') | Out-Null
    $rc = $LASTEXITCODE
    $sent2 = @(Tree $out2)
    $nc = @($sent2 | Where-Object { $_ -like 'candles\*' }).Count
    $rt = Join-Path $out2 'sent\trades.csv'
    Say ('10 REAL folder, dry: exit ' + $rc + ', ' + $sent2.Count + ' files would go, ' + $nc + ' of them candle or fill files; log: ' + ((LogLines $out2) -join ' / '))
    $g10 = ($rc -eq 0) -and (-not ((LogLines $out2) -join ' ' -match 'error|candles:|scalp:')) -and (Test-Path -LiteralPath $rt) -and ((Get-Item -LiteralPath $rt).Length -gt 200)
    Say ('11 real trades.csv as sent: ' + (Get-Item -LiteralPath $rt).Length + ' bytes, sha256 ' + (Sha $rt))
    $bars = @(Get-ChildItem -LiteralPath $real -File | Where-Object { $_.Name -match '^bars_.*[.]csv$' } | Sort-Object Name)
    $fl = @(Get-ChildItem -LiteralPath $real -File | Where-Object { $_.Name -match '^fills_.*[.]csv$' })
    $kb = 0
    if ($bars.Count -gt 0) { $kb = [int](($bars | Measure-Object Length -Sum).Sum / 1KB) }
    Say ('12 candle files on the server: ' + $bars.Count + ' (' + $kb + ' KB), fill logs: ' + $fl.Count + ', scalp log there: ' + (Test-Path -LiteralPath (Join-Path $real 'scalp\scalp_trades.csv')))
    $groups = $bars | Group-Object { $_.Name.Substring(5, $_.Name.Length - 18) }
    foreach ($g in $groups) {
        $ns = @($g.Group | ForEach-Object { $_.Name.Substring($_.Name.Length - 12, 8) } | Sort-Object)
        $newest = ($g.Group | Sort-Object LastWriteTimeUtc -Descending)[0]
        Say ('  ' + $g.Name + ': ' + $g.Count + ' days, ' + $ns[0] + ' to ' + $ns[-1] + ', last written ' + [int]([DateTime]::UtcNow - $newest.LastWriteTimeUtc).TotalMinutes + ' min ago')
    }
    $mnq = @($bars | Where-Object { $_.Name -like 'bars_MNQ*' })
    if ($mnq.Count -gt 0) {
        $f = $mnq[-1]
        $ll = @((Read-Shared $f.FullName) -split "`r?`n" | Where-Object { $_.Length -gt 0 })
        Say ('13 ' + $f.Name + ': ' + $ll.Count + ' lines / ' + $ll[0] + ' / ' + $ll[1] + ' / ' + $ll[-1])
    }
    $ok = $same -and ($ne -eq 0) -and $g3 -and $c1 -and $c2 -and $g5 -and $g8 -and $g9 -and $g10
    if (-not $ok) { Say ('RESULT: a check failed (' + (($same, ($ne -eq 0), $g3, $c1, $c2, $g5, $g8, $g9, $g10) -join ' ') + '). Nothing was installed.') }
    else {
        $dst = Join-Path $inst 'export.ps1'
        $prev = Join-Path $inst 'export.prev.ps1'
        Copy-Item -LiteralPath $dst -Destination $prev -Force
        Copy-Item -LiteralPath $ps1 -Destination $dst -Force
        New-Item -ItemType File -Force -Path (Join-Path $inst 'beat-now') | Out-Null
        $before = (LogLines $inst).Count
        $pr = Start-Process powershell.exe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $dst + '"') -WindowStyle Hidden -PassThru
        $done = $pr.WaitForExit(25000)
        $new = @(LogLines $inst | Select-Object -Skip $before)
        $bad = (($new -join ' ') -match 'error:') -or ($done -and $pr.ExitCode -ne 0) -or (-not (($new -join ' ') -match 'sent heartbeat'))
        if ($bad) {
            Copy-Item -LiteralPath $prev -Destination $dst -Force
            Say ('RESULT: the new export FAILED its first real run (' + ($new -join ' / ') + '). The old export is back in place.')
        }
        elseif ($done) { Say ('RESULT: INSTALLED. First real run finished; log: ' + ($new -join ' / ')) }
        else { Say ('RESULT: INSTALLED. First real run sent its heartbeat and is still sending candle files; log so far: ' + ($new -join ' / ')) }
    }
}
catch {
    Say ('FAILED: ' + $_.Exception.Message + ' (line ' + $_.InvocationInfo.ScriptLineNumber + ')')
}
[IO.File]::WriteAllText((Join-Path $t 'report.txt'), ($rep -join "`r`n"))
Write-Host '--- end of test ---'
