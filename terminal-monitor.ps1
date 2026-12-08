<#
  llama-server monitor for the terminal (PowerShell)

  Shows GPU and server stats in the console instead of a browser page.
  No Python and no helper needed: it calls nvidia-smi and llama-server itself.

  Examples
    .\	erminal-monitor.ps1 -ApiKey mysecret123
    .\	erminal-monitor.ps1 -Url http://127.0.0.1:8080 -ApiKey mysecret123 -Label "ctx 114688" -Log

  Keys: q = quit
  Tip : make the window about 100 columns wide and 40 rows tall.
#>
param(
  [string]$Url = 'http://127.0.0.1:8080',
  [string]$ApiKey = '',
  [double]$Interval = 1.0,
  [string]$Label = '',
  [switch]$Log,
  [int]$MaxFrames = 0
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar of Invoke-WebRequest is very slow in Windows PowerShell
$ci = [System.Globalization.CultureInfo]::InvariantCulture
$Url = $Url.TrimEnd('/')
$hdr = @{}
if ($ApiKey) { $hdr['Authorization'] = 'Bearer ' + $ApiKey }
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# ASCII-only source: block characters are built from code points
$FULL  = [string][char]0x2588
$LIGHT = [string][char]0x2591
$SPARK = @(0x2581..0x2588 | ForEach-Object { [string][char]$_ })

# ---------------------------------------------------------------- helpers
function Num([string]$s) {
  $d = 0.0
  if ([double]::TryParse($s.Trim(), [System.Globalization.NumberStyles]::Float, $ci, [ref]$d)) { return $d }
  return $null
}
function N0($v) { if ($null -eq $v) { return '-' }; return ([math]::Round([double]$v)).ToString('N0', $ci) }
function N1($v) {
  if ($null -eq $v) { return '-' }
  $d = [double]$v
  if ($d -ge 100) { return N0 $d }
  return $d.ToString('F1', $ci)
}
function Bar($frac, [int]$width) {
  if ($null -eq $frac) { $frac = 0 }
  if ($frac -lt 0) { $frac = 0 }
  if ($frac -gt 1) { $frac = 1 }
  $n = [int][math]::Round($frac * $width)
  return ($FULL * $n) + ($LIGHT * ($width - $n))
}
function Spark($list, [int]$width, $max) {
  $vals = @($list)
  if ($vals.Count -gt $width) { $vals = $vals[($vals.Count - $width)..($vals.Count - 1)] }
  if ($null -eq $max -or $max -le 0) {
    $max = 1
    foreach ($v in $vals) { if ($null -ne $v -and $v -gt $max) { $max = $v } }
  }
  $sb = New-Object System.Text.StringBuilder
  foreach ($v in $vals) {
    if ($null -eq $v) { [void]$sb.Append(' ') }
    else {
      $i = [int][math]::Floor([double]$v / $max * 7.999)
      if ($i -lt 0) { $i = 0 }
      if ($i -gt 7) { $i = 7 }
      [void]$sb.Append($SPARK[$i])
    }
  }
  return $sb.ToString().PadLeft($width)
}
function Median($a) {
  $s = @($a | Sort-Object)
  $n = $s.Count
  if ($n -eq 0) { return $null }
  if ($n % 2 -eq 1) { return $s[($n - 1) / 2] }
  return ($s[$n / 2 - 1] + $s[$n / 2]) / 2
}
function LvColor([string]$lv) {
  if ($lv -eq 'crit') { return 'Red' }
  if ($lv -eq 'warn') { return 'Yellow' }
  return 'Green'
}
function S($t, $c = 'Gray') { [pscustomobject]@{ T = [string]$t; C = $c } }

# ---------------------------------------------------------------- data sources
function Get-Health {
  try { [void](Invoke-WebRequest -Uri ($Url + '/health') -TimeoutSec 2 -UseBasicParsing); return 'ok' }
  catch {
    $resp = $_.Exception.Response
    if ($resp -and [int]$resp.StatusCode -eq 503) { return 'loading' }
    return 'offline'
  }
}
function Get-Json([string]$path) {
  try { return Invoke-RestMethod -Uri ($Url + $path) -Headers $hdr -TimeoutSec 2 -UseBasicParsing } catch { return $null }
}
function Get-Metrics {
  try {
    $r = Invoke-WebRequest -Uri ($Url + '/metrics') -Headers $hdr -TimeoutSec 2 -UseBasicParsing
    $m = @{}
    foreach ($line in ($r.Content -split "`n")) {
      if ($line -match '^llamacpp:([a-z_]+)(?:\{[^}]*\})?\s+([-0-9.eE+]+)') { $m[$Matches[1]] = Num $Matches[2] }
    }
    return $m
  } catch { return $null }
}

$script:smi = $null
$found = Get-Command nvidia-smi -ErrorAction SilentlyContinue
if ($found) { $script:smi = $found.Source }
else {
  foreach ($p in @('C:\Windows\System32\nvidia-smi.exe', 'C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe')) {
    if (Test-Path $p) { $script:smi = $p; break }
  }
}
function Get-Gpu {
  if (-not $script:smi) { return $null }
  try {
    $out = & $script:smi '--query-gpu=name,memory.used,memory.total,temperature.gpu,power.draw,power.limit,clocks.gr,clocks.max.gr,utilization.gpu,clocks.mem,clocks.max.mem,utilization.memory' '--format=csv,noheader,nounits' 2>$null
    $line = @($out)[0]
    if (-not $line) { return $null }
    $p = @($line -split ',\s*')
    if ($p.Count -lt 12) { return $null }
    return [pscustomobject]@{
      Name = $p[0].Trim(); UsedMiB = Num $p[1]; TotalMiB = Num $p[2]; Temp = Num $p[3]
      Power = Num $p[4]; PowerLimit = Num $p[5]; Clock = Num $p[6]; ClockMax = Num $p[7]
      Util = Num $p[8]; MemClock = Num $p[9]; MemClockMax = Num $p[10]; MemUtil = Num $p[11]
    }
  } catch { return $null }
}

# ---------------------------------------------------------------- state
$script:lines = New-Object System.Collections.ArrayList
$script:prevCount = 0
$genHist = New-Object System.Collections.ArrayList
$pwrHist = New-Object System.Collections.ArrayList
$requests = New-Object System.Collections.ArrayList
$prevM = $null; $prevSlot = $null; $propsData = $null; $propsAt = [datetime]::MinValue
$lastGen = $null; $lastPP = $null; $pending = $null; $lastNCtx = $null
$slowCount = 0; $slowAlert = $null
$sw = [System.Diagnostics.Stopwatch]::StartNew(); $prevT = $null
$modelText = ''
$logPath = $null
if ($Log) {
  $dir = $PSScriptRoot; if (-not $dir) { $dir = (Get-Location).Path }
  $logPath = Join-Path $dir 'llama-requests.csv'
  if (-not (Test-Path $logPath)) { Set-Content -Path $logPath -Value 'time,label,context,prompt_tokens,prompt_tok_s,prompt_seconds,generated_tokens,gen_tok_s' -Encoding UTF8 }
}

function AddL($segs) { [void]$script:lines.Add(@($segs)) }

function Draw {
  $w = 110
  try { $w = $Host.UI.RawUI.WindowSize.Width - 1 } catch {}
  if ($w -lt 40) { $w = 40 }
  try {
    $top = $Host.UI.RawUI.WindowPosition.Y
    $Host.UI.RawUI.CursorPosition = New-Object System.Management.Automation.Host.Coordinates -ArgumentList 0, $top
  } catch {}
  foreach ($line in $script:lines) {
    $used = 0
    foreach ($seg in $line) {
      $t = $seg.T
      if ($used + $t.Length -gt $w) { $t = $t.Substring(0, [math]::Max(0, $w - $used)) }
      if ($t.Length -gt 0) { Write-Host $t -NoNewline -ForegroundColor $seg.C }
      $used += $t.Length
    }
    Write-Host (' ' * [math]::Max(0, $w - $used))
  }
  for ($i = $script:lines.Count; $i -lt $script:prevCount; $i++) { Write-Host (' ' * $w) }
  $script:prevCount = $script:lines.Count
}

# ---------------------------------------------------------------- main loop
try { Clear-Host } catch {}
try { [Console]::CursorVisible = $false } catch {}
$frames = 0
try {
  while ($true) {
    $loopStart = $sw.Elapsed.TotalSeconds
    $now = Get-Date
    $script:lines.Clear()
    $alerts = New-Object System.Collections.ArrayList
    $err = $null
    $health = 'offline'; $busy = $false; $genSample = $null
    $nCtx = $null; $ctxUsed = $null; $nDecoded = $null; $m = $null

    try {
      $health = Get-Health
      if ($health -eq 'ok') {
        if ($null -eq $propsData -or ($now - $propsAt).TotalSeconds -gt 30) {
          $pd = Get-Json '/props'
          if ($pd) {
            $propsData = $pd; $propsAt = $now
            $name = ''
            if ($pd.model_alias) { $name = [string]$pd.model_alias } elseif ($pd.model_path) { $name = Split-Path -Leaf ([string]$pd.model_path) }
            $modelText = $name
            if ($pd.build_info) { $modelText = ($name + '  ' + [string]$pd.build_info).Trim() }
          }
        }

        $slots = Get-Json '/slots'
        $slot = $null
        if ($slots) { $slot = @($slots)[0] }
        $task = $null
        if ($slot) {
          $nt = $slot.next_token
          if ($nt -is [array]) { $nt = $nt[0] }
          if ($nt -and $null -ne $nt.n_decoded) { $nDecoded = [double]$nt.n_decoded } elseif ($null -ne $slot.n_decoded) { $nDecoded = [double]$slot.n_decoded }
          foreach ($k in @('n_past', 'n_tokens', 'n_cache_tokens')) { if ($null -ne $slot.$k) { $ctxUsed = [double]$slot.$k; break } }
          if ($null -ne $slot.is_processing) { $busy = [bool]$slot.is_processing } elseif ($slot.state -eq 1) { $busy = $true }
          if ($slot.n_ctx) { $nCtx = [double]$slot.n_ctx }
          $task = $slot.id_task
        }
        if (-not $nCtx -and $propsData -and $propsData.default_generation_settings -and $propsData.default_generation_settings.n_ctx) { $nCtx = [double]$propsData.default_generation_settings.n_ctx }
        if ($nCtx) { $lastNCtx = $nCtx }

        $m = Get-Metrics
        $dt = 0.0
        if ($null -ne $prevT) { $dt = $sw.Elapsed.TotalSeconds - $prevT }
        $prevT = $sw.Elapsed.TotalSeconds

        if ($busy -and $null -ne $nDecoded -and $prevSlot -and $prevSlot.Busy -and $prevSlot.Task -eq $task -and $null -ne $prevSlot.Decoded -and $dt -gt 0) {
          $d = $nDecoded - $prevSlot.Decoded
          if ($d -gt 0) { $genSample = $d / $dt }
        }

        if ($m -and $prevM) {
          $dPP = [double]$m['prompt_tokens_total'] - [double]$prevM['prompt_tokens_total']
          $dPPs = [double]$m['prompt_seconds_total'] - [double]$prevM['prompt_seconds_total']
          $dGen = [double]$m['tokens_predicted_total'] - [double]$prevM['tokens_predicted_total']
          $dGens = [double]$m['tokens_predicted_seconds_total'] - [double]$prevM['tokens_predicted_seconds_total']
          if ($dPP -gt 0 -and $dPPs -gt 0) {
            $lastPP = [pscustomobject]@{ Rate = $dPP / $dPPs; Tokens = $dPP }
            if ($pending) { $pending = [pscustomobject]@{ Tokens = $pending.Tokens + $dPP; Secs = $pending.Secs + $dPPs } }
            else { $pending = [pscustomobject]@{ Tokens = $dPP; Secs = $dPPs } }
          }
          if ($dGen -gt 0 -and $dGens -gt 0) {
            $rate = $dGen / $dGens
            $lastGen = [pscustomobject]@{ Rate = $rate; Tokens = $dGen }
            if ($null -eq $genSample) { $genSample = $rate }
            $req = [pscustomobject]@{
              At = $now; Label = $Label; Ctx = $lastNCtx
              PpTok = $(if ($pending) { $pending.Tokens } else { $null })
              PpRate = $(if ($pending) { $pending.Tokens / $pending.Secs } else { $null })
              PpSecs = $(if ($pending) { $pending.Secs } else { $null })
              GenTok = $dGen; GenRate = $rate
            }
            $requests.Insert(0, $req)
            if ($requests.Count -gt 50) { $requests.RemoveAt($requests.Count - 1) }
            $pending = $null
            if ($logPath) {
              $row = @($now.ToString('s'), ('"' + $Label.Replace('"', '""') + '"'), (N0 $req.Ctx).Replace(',', ''), (N0 $req.PpTok).Replace(',', ''),
                $(if ($null -ne $req.PpRate) { $req.PpRate.ToString('F2', $ci) } else { '' }),
                $(if ($null -ne $req.PpSecs) { $req.PpSecs.ToString('F2', $ci) } else { '' }),
                (N0 $req.GenTok).Replace(',', ''), $req.GenRate.ToString('F2', $ci)) -join ','
              Add-Content -Path $logPath -Value $row -Encoding UTF8
            }
          }
        }
        if ($m) { $prevM = $m }
        $prevSlot = [pscustomobject]@{ Busy = $busy; Task = $task; Decoded = $nDecoded }

        # slow-generation detection
        $rates = @($requests | Where-Object { $_.GenTok -ge 100 -and $_.GenRate -gt 0 } | Select-Object -First 10 | ForEach-Object { $_.GenRate })
        $baseline = $null
        if ($rates.Count -ge 3) { $baseline = Median $rates }
        if ($busy -and $null -ne $genSample -and $baseline) {
          if ($genSample -lt $baseline * 0.4) { $slowCount++ } else { $slowCount = 0 }
          if ($slowCount -ge 3) { $slowAlert = [pscustomobject]@{ Rate = $genSample; Base = $baseline; At = $now } }
        } elseif (-not $busy) { $slowCount = 0 }
      }
    } catch { $err = $_.Exception.Message }

    [void]$genHist.Add($genSample); if ($genHist.Count -gt 120) { $genHist.RemoveAt(0) }
    $gpu = Get-Gpu
    if ($gpu) { [void]$pwrHist.Add($gpu.Power) } else { [void]$pwrHist.Add($null) }
    if ($pwrHist.Count -gt 120) { $pwrHist.RemoveAt(0) }

    # ------------------------------------------------ build the screen
    $statusText = 'Offline'; $statusColor = 'Red'
    if ($health -eq 'loading') { $statusText = 'Loading model'; $statusColor = 'Yellow' }
    elseif ($health -eq 'ok') { if ($busy) { $statusText = 'Generating'; $statusColor = 'Green' } else { $statusText = 'Idle'; $statusColor = 'Cyan' } }
    AddL @((S 'llama-server monitor  ' 'White'), (S ('[' + $statusText + ']') $statusColor), (S ('  ' + $modelText) 'DarkGray'), (S ('   ' + $now.ToString('HH:mm:ss')) 'DarkGray'))
    AddL @((S ('server ' + $Url) 'DarkGray'))
    AddL @((S ''))

    AddL @((S 'GPU' 'Cyan'), (S $(if ($gpu) { '  ' + $gpu.Name } else { '' }) 'DarkGray'))
    if ($gpu) {
      $freeMiB = $gpu.TotalMiB - $gpu.UsedMiB
      $vl = ''; if ($freeMiB -le 512) { $vl = 'crit' } elseif ($freeMiB -le 1024) { $vl = 'warn' }
      AddL @((S ' VRAM    ' 'Gray'), (S (Bar ($gpu.UsedMiB / $gpu.TotalMiB) 30) (LvColor $vl)),
             (S ('  {0:F1} / {1:F1} GB' -f ($gpu.UsedMiB / 1024), ($gpu.TotalMiB / 1024)) 'White'), (S ('   ' + (N0 $freeMiB) + ' MiB free') 'Gray'))
      $tl = ''; if ($gpu.Temp -ge 85) { $tl = 'crit' } elseif ($gpu.Temp -ge 80) { $tl = 'warn' }
      AddL @((S ' Temp    ' 'Gray'), (S ((N0 $gpu.Temp) + ' C') (LvColor $tl)),
             (S ('     Power ' + (N0 $gpu.Power) + ' / ' + (N0 $gpu.PowerLimit) + ' W') 'White'),
             (S ('     GPU load ' + (N0 $gpu.Util) + '%') 'White'))
      AddL @((S ' Clock   ' 'Gray'), (S ((N0 $gpu.Clock) + ' / ' + (N0 $gpu.ClockMax) + ' MHz') 'White'),
             (S ('     Memory clock ' + (N0 $gpu.MemClock) + ' MHz') 'White'),
             (S ('     Memory load ' + (N0 $gpu.MemUtil) + '%') 'White'))
      AddL @((S ' Power   ' 'Gray'), (S (Spark $pwrHist 60 $gpu.PowerLimit) 'Magenta'), (S '  last 60 s' 'DarkGray'))
      if ($freeMiB -le 512) { [void]$alerts.Add(@('crit', ('VRAM almost full (' + (N0 $freeMiB) + ' MiB free). The driver may spill into system RAM and slow the model sharply. Lower -c or close GPU programs.'))) }
      elseif ($freeMiB -le 1024) { [void]$alerts.Add(@('warn', ('VRAM is getting full (' + (N0 $freeMiB) + ' MiB free).'))) }
      if ($gpu.Temp -ge 85) { [void]$alerts.Add(@('crit', ('GPU is at ' + (N0 $gpu.Temp) + ' C.'))) }
      elseif ($gpu.Temp -ge 80) { [void]$alerts.Add(@('warn', ('GPU temperature ' + (N0 $gpu.Temp) + ' C.'))) }
    } else {
      AddL @((S ' nvidia-smi not available - GPU stats are off.' 'Yellow'))
    }
    AddL @((S ''))

    AddL @((S 'Server' 'Cyan'))
    if ($health -eq 'ok') {
      if ($busy -and $null -ne $genSample) {
        AddL @((S ' Generation  ' 'Gray'), (S ((N1 $genSample) + ' tok/s') 'Green'), (S ('   live, ' + (N0 $nDecoded) + ' tokens so far') 'DarkGray'))
      } elseif ($lastGen) {
        AddL @((S ' Generation  ' 'Gray'), (S ((N1 $lastGen.Rate) + ' tok/s') 'White'), (S ('   last request, ' + (N0 $lastGen.Tokens) + ' tokens') 'DarkGray'))
      } else {
        AddL @((S ' Generation  ' 'Gray'), (S 'waiting for a request' 'DarkGray'))
      }
      if ($lastPP) { AddL @((S ' Prompt      ' 'Gray'), (S ((N1 $lastPP.Rate) + ' tok/s') 'White'), (S ('   last prompt, ' + (N0 $lastPP.Tokens) + ' tokens') 'DarkGray')) }
      else { AddL @((S ' Prompt      ' 'Gray'), (S 'waiting for a request' 'DarkGray')) }
      if ($ctxUsed -ne $null -and $nCtx) {
        $pct = [math]::Min(100, $ctxUsed / $nCtx * 100)
        $cl = ''; if ($pct -ge 90) { $cl = 'crit' } elseif ($pct -ge 80) { $cl = 'warn' }
        AddL @((S ' Context     ' 'Gray'), (S (Bar ($pct / 100) 30) (LvColor $cl)), (S ('  {0:F1}%  ' -f $pct) 'White'), (S ((N0 $ctxUsed) + ' / ' + (N0 $nCtx) + ' tokens') 'Gray'))
        if ($pct -ge 90) { [void]$alerts.Add(@('crit', ('Context ' + (N0 $pct) + '% full. Claude Code should compact soon.'))) }
        elseif ($pct -ge 80) { [void]$alerts.Add(@('warn', ('Context ' + (N0 $pct) + '% full.'))) }
      } elseif ($nCtx) {
        AddL @((S ' Context     ' 'Gray'), (S ((N0 $nCtx) + ' tokens available') 'White'))
      }
      if ($m -and $null -ne $m['tokens_predicted_total']) {
        $gs = $m['tokens_predicted_seconds_total']; $ps = $m['prompt_seconds_total']
        $avgG = $null; if ($gs -gt 0) { $avgG = $m['tokens_predicted_total'] / $gs }
        $avgP = $null; if ($ps -gt 0) { $avgP = $m['prompt_tokens_total'] / $ps }
        AddL @((S ' Totals      ' 'Gray'), (S ((N0 $m['tokens_predicted_total']) + ' generated (avg ' + (N1 $avgG) + ' tok/s)   ' + (N0 $m['prompt_tokens_total']) + ' prompt (avg ' + (N1 $avgP) + ' tok/s)') 'White'))
        if ($m['requests_deferred'] -gt 0) { [void]$alerts.Add(@('warn', ((N0 $m['requests_deferred']) + ' request(s) waiting - the single slot is busy.'))) }
      } else {
        AddL @((S ' Totals need --metrics on the server command.' 'Yellow'))
      }
      AddL @((S ' Gen speed   ' 'Gray'), (S (Spark $genHist 60 $null) 'Cyan'), (S '  last 60 s' 'DarkGray'))
    } elseif ($health -eq 'loading') {
      AddL @((S ' The server is loading the model...' 'Yellow'))
    } else {
      AddL @((S (' Cannot reach ' + $Url + '. Is llama-server running?') 'Red'))
    }
    if ($slowAlert -and ($now - $slowAlert.At).TotalSeconds -lt 60) {
      [void]$alerts.Add(@('crit', ('Generation slowed to ' + (N1 $slowAlert.Rate) + ' tok/s (typical ' + (N1 $slowAlert.Base) + '). Usually VRAM spilled into system RAM - check shared GPU memory in Task Manager.')))
    }
    AddL @((S ''))

    if ($alerts.Count -gt 0) {
      AddL @((S 'Alerts' 'Yellow'))
      foreach ($a in $alerts) { AddL @((S (' ! ' + $a[1]) $(if ($a[0] -eq 'crit') { 'Red' } else { 'Yellow' }))) }
      AddL @((S ''))
    }

    AddL @((S 'Recent requests' 'Cyan'))
    if ($requests.Count -eq 0) { AddL @((S ' none yet' 'DarkGray')) }
    else {
      AddL @((S ('  time      ' + 'prompt tok'.PadLeft(11) + 'prompt tok/s'.PadLeft(14) + 'gen tok'.PadLeft(9) + 'gen tok/s'.PadLeft(11) + '  label') 'DarkGray'))
      foreach ($r in ($requests | Select-Object -First 8)) {
        AddL @((S ('  ' + $r.At.ToString('HH:mm:ss') + '  ' + (N0 $r.PpTok).PadLeft(10) + (N1 $r.PpRate).PadLeft(14) + (N0 $r.GenTok).PadLeft(9) + (N1 $r.GenRate).PadLeft(11) + '  ' + $r.Label) 'White'))
      }
    }
    if ($err) { AddL @((S ''), (S ('error: ' + $err) 'Red')) }
    AddL @((S ''))
    AddL @((S 'q = quit' 'DarkGray'))

    Draw

    $frames++
    if ($MaxFrames -gt 0 -and $frames -ge $MaxFrames) { break }
    # wait for the next tick, but react to the q key
    $wait = $Interval - ($sw.Elapsed.TotalSeconds - $loopStart)
    $quit = $false
    while ($wait -gt 0) {
      try {
        if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true); if ($k.KeyChar -eq 'q' -or $k.KeyChar -eq 'Q') { $quit = $true; break } }
      } catch {}
      $step = [math]::Min($wait, 0.1)
      Start-Sleep -Milliseconds ([int]($step * 1000))
      $wait -= $step
    }
    if ($quit) { break }
  }
}
finally {
  try { [Console]::CursorVisible = $true } catch {}
  Write-Host ''
}
