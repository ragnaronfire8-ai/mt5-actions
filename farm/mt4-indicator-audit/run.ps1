param(
  [string]$Batch = '1',
  [string]$FromDate = '2026.12.07',
  [string]$ToDate = '2026.12.19'
)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$root = (Get-Location).Path
$auditDir = Join-Path $root 'farm\mt4-indicator-audit'
$work = Join-Path $root 'mt4-work'
$results = Join-Path $root 'mt4-results'
New-Item -ItemType Directory -Force -Path $work, $results | Out-Null
$logFile = Join-Path $results 'run-log.txt'
$script:demoLogin = ''
$script:demoPassword = ''
$script:demoServer = ''
function Log($m) { $line = "[$(Get-Date -Format 'HH:mm:ss')] $m"; [Console]::Out.WriteLine($line); [Console]::Out.Flush(); Add-Content -Path $logFile -Value $line }
function Redact([string]$s) {
  if ($env:PACK_PASSWORD) { $s = $s.Replace($env:PACK_PASSWORD, '***') }
  if ($script:demoPassword) { $s = $s.Replace($script:demoPassword, '***') }
  if ($script:demoLogin) { $s = $s.Replace($script:demoLogin, '***') }
  return $s
}
$batches = [ordered]@{
  '1' = @(@{label='PHANTOM'; pattern='*PHANTOM V5'}, @{label='DonForex'; pattern='*DonForex*'})
  '2' = @(@{label='AsiaBamBooM5'; pattern='*Asia BamBooM5*'}, @{label='SuporteResistencia'; pattern='*SuporteResistencia*'})
  '3' = @(@{label='EMA'; pattern='EMA Crossover Signal'}, @{label='BOOM'; pattern='*BOOM BLASTER*'}, @{label='MARKET'; pattern='*MARKET KILLER*'})
  '4' = @(@{label='Arrow'; pattern='Arrow Micro'}, @{label='Pivot'; pattern='Pivot Zone'}, @{label='Signal'; pattern='Signal'}, @{label='Binary861'; pattern='861_B-options-signals'})
}
$batchKeys = if ($Batch -eq 'all') { @('1','2','3','4') } else { @($Batch) }
$indicators = @()
foreach ($k in $batchKeys) { $indicators += $batches[$k] }
Log "MT4 indicator audit batch=$Batch indicators=$($indicators.label -join ',') tester $FromDate..$ToDate EURUSD M1 + XAUUSD M5; DLL imports OFF; live trading OFF; fresh demo only; no orders placed by ProbeEA"

# ---- decrypt pack inside runner only, inventory, refuse DLLs ----
$enc = Join-Path $auditDir 'mt4-indicators-test-pack.zip.enc'
$zip = Join-Path $work 'mt4-indicators-test-pack.zip'
if (-not (Test-Path $enc)) { throw "encrypted pack not found: $enc" }
if (-not $env:PACK_PASSWORD) { throw 'PACK_PASSWORD secret missing' }
$openssl = @('C:\Program Files\Git\usr\bin\openssl.exe', 'C:\Program Files\OpenSSL-Win64\bin\openssl.exe') | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $openssl) { $openssl = (Get-Command openssl -ErrorAction SilentlyContinue).Source }
if (-not $openssl) { throw 'openssl not found on runner' }
& $openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in $enc -out $zip -pass env:PACK_PASSWORD
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $zip)) { throw 'pack decryption failed' }
Log "pack decrypted in runner: zip_bytes=$((Get-Item $zip).Length)"
$pack = Join-Path $work 'pack'
New-Item -ItemType Directory -Force -Path $pack | Out-Null; Log 'extracting pack with tar'; & tar.exe -xf $zip -C $pack; Log "tar exit=$LASTEXITCODE"; if ($LASTEXITCODE -ne 0) { throw 'pack extraction failed' }
Remove-Item $zip -Force
$ex4 = @(Get-ChildItem $pack -Recurse -Filter '*.ex4')
$tpl = @(Get-ChildItem $pack -Recurse -Filter '*.tpl')
$dll = @(Get-ChildItem $pack -Recurse -Filter '*.dll')
Log "pack inventory: ex4=$($ex4.Count) tpl=$($tpl.Count) dll=$($dll.Count)"
$ex4 | ForEach-Object { Log "  ex4: $($_.Name)" }
if ($dll.Count -gt 0) { throw 'DLL found in pack; aborting (no DLL execution allowed)' }
foreach ($ind in $indicators) {
  $f = $ex4 | Where-Object { $_.BaseName -like $ind.pattern } | Sort-Object { $_.BaseName.Length } -Descending | Select-Object -First 1
  if (-not $f) { Log "WARNING indicator file missing for $($ind.label): pattern $($ind.pattern)" } else { $ind.path = $f.FullName; $ind.name = $f.BaseName; Log "matched $($ind.label) -> $($f.Name)" }
}

# ---- install official MT4 (Exness fallback) ----
$urls = @(
  'https://download.mql5.com/cdn/web/exness.technologies.ltd/mt4/exness4setup.exe',
  'https://download.mql5.com/cdn/web/metaquotes.software.corp/mt4/mt4setup.exe'
)
$terminal = $null
foreach ($u in $urls) {
  try {
    $setup = Join-Path $work 'mt4setup.exe'
    Log "downloading MT4 installer: $u"
    & curl.exe -L --fail --max-time 180 --retry 2 -o $setup $u; if ($LASTEXITCODE -ne 0) { throw "installer download failed exit=$LASTEXITCODE" }
    Log "installer bytes=$((Get-Item $setup).Length); running /auto"
    $p = Start-Process $setup -ArgumentList '/auto' -PassThru
    $termPaths = @('C:\Program Files (x86)\MetaTrader 4\terminal.exe','C:\Program Files\MetaTrader 4\terminal.exe','C:\Program Files (x86)\Exness MetaTrader 4\terminal.exe','C:\Program Files\Exness MetaTrader 4\terminal.exe')
    for ($wi = 0; $wi -lt 18; $wi++) {
      Start-Sleep -Seconds 10
      $foundTerm = $termPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
      Log "installer wait $($wi*10)s exited=$($p.HasExited) terminal_found=$([bool]$foundTerm)"
      if ($p.HasExited) { break }
      if ($foundTerm -and $wi -ge 3) { Log 'terminal present; stopping installer'; Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; break }
    }
    if (-not $p.HasExited) { Log 'installer timeout 180s; killing'; Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 5
    $cand = @('C:\Program Files (x86)\MetaTrader 4\terminal.exe','C:\Program Files\MetaTrader 4\terminal.exe','C:\Program Files (x86)\Exness MetaTrader 4\terminal.exe','C:\Program Files\Exness MetaTrader 4\terminal.exe') | Where-Object { Test-Path $_ } | ForEach-Object { [pscustomobject]@{FullName=$_} }
    if ($cand.Count -gt 0) { $terminal = $cand[0].FullName; break }
    Log 'terminal.exe not found after this installer'
  } catch { Log "installer failed: $($_.Exception.Message)" }
}
if (-not $terminal) { throw 'MT4 terminal.exe not found after install attempts' }
$mt4 = Split-Path $terminal -Parent
Log "MT4 terminal: $terminal"

# ---- copy indicators/templates, write + compile ProbeEA ----
$indDir = Join-Path $mt4 'MQL4\Indicators\Audit'
$expDir = Join-Path $mt4 'MQL4\Experts'
$tplDir = Join-Path $mt4 'templates'
$presetDir = Join-Path $mt4 'MQL4\Presets'
New-Item -ItemType Directory -Force -Path $indDir, $expDir, $tplDir, $presetDir | Out-Null
$ex4 | ForEach-Object { Copy-Item $_.FullName -Destination $indDir -Force }
$tpl | ForEach-Object { Copy-Item $_.FullName -Destination $tplDir -Force }
Log "copied $($ex4.Count) ex4 to MQL4\\Indicators\\Audit and $($tpl.Count) tpl to templates"
$ea = @'
#property strict
extern string IndicatorName = "PHANTOM 3.0";
extern string InpLabel = "PHANTOM";
int fh = INVALID_HANDLE;
datetime curBar = 0;
int tickNo = 0;
string lastVals = "";
string Vals(int shift) {
  string s = "";
  for(int b = 0; b < 12; b++) {
    double v = iCustom(NULL, 0, IndicatorName, b, shift);
    if(v == EMPTY_VALUE || v == 0.0) s += ",";
    else s += "," + DoubleToString(v, 8);
  }
  return s;
}
void Row(string ev, datetime bar, int shift) {
  if(fh == INVALID_HANDLE) return;
  string line = ev + "," + IntegerToString((long)bar) + "," + TimeToString(bar, TIME_DATE|TIME_SECONDS) + "," + IntegerToString(tickNo) + "," +
    DoubleToString(Open[shift], Digits) + "," + DoubleToString(High[shift], Digits) + "," + DoubleToString(Low[shift], Digits) + "," + DoubleToString(Close[shift], Digits) + Vals(shift);
  FileWriteString(fh, line + "\r\n");
  FileFlush(fh);
}
int OnInit() {
  string fn = "probe_" + InpLabel + "_" + Symbol() + "_" + IntegerToString(Period()) + ".csv";
  fh = FileOpen(fn, FILE_WRITE|FILE_TXT|FILE_ANSI);
  if(fh != INVALID_HANDLE) FileWriteString(fh, "event,bar,time,tick,o,h,l,c,b0,b1,b2,b3,b4,b5,b6,b7,b8,b9,b10,b11\r\n");
  Print("ProbeEA init ", IndicatorName, " file=", fn, " handle=", fh, " dllAllowed=", IsDllsAllowed(), " tradeAllowed=", IsTradeAllowed());
  return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) {
  if(curBar != 0 && Bars > 3) {
    for(int sh = 3; sh >= 1; sh--) Row("FINAL", Time[sh], sh);
  }
  if(fh != INVALID_HANDLE) { FileClose(fh); fh = INVALID_HANDLE; }
}
void OnTick() {
  tickNo++;
  if(Bars < 5) return;
  if(Time[0] != curBar) {
    if(curBar != 0) {
      Row("CLOSE1", Time[1], 1);
      if(Bars > 3) Row("CLOSE2", Time[2], 2);
      if(Bars > 4) Row("FINAL", Time[3], 3);
    }
    curBar = Time[0];
    lastVals = Vals(0);
    Row("FIRST", curBar, 0);
  } else {
    string v = Vals(0);
    if(v != lastVals) { lastVals = v; Row("CHANGE", curBar, 0); }
  }
}
'@
$eaPath = Join-Path $expDir 'ProbeEA.mq4'
Set-Content -Path $eaPath -Value $ea -Encoding ASCII
$metaeditor = Join-Path $mt4 'metaeditor.exe'
if (Test-Path $metaeditor) {
  $cp = Start-Process $metaeditor -ArgumentList "/compile:`"$eaPath`"", '/log' -PassThru; if (-not $cp.WaitForExit(120000)) { Log 'metaeditor timeout; killing'; Stop-Process -Id $cp.Id -Force -ErrorAction SilentlyContinue }
  Log "metaeditor compile exit=$($cp.ExitCode)"
} else { Log 'metaeditor.exe not found' }
if (-not (Test-Path (Join-Path $expDir 'ProbeEA.ex4'))) { throw 'ProbeEA.ex4 compile failed' }
Log 'ProbeEA compiled OK'

function Get-JournalText {
  $txt = ''
  foreach ($d in @((Join-Path $mt4 'logs'), (Join-Path $mt4 'MQL4\Logs'))) {
    if (Test-Path $d) {
      Get-ChildItem $d -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 2 | ForEach-Object {
        try { $txt += (Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue) } catch {}
      }
    }
  }
  return $txt
}
function Write-Config($path, $extra) {
  $pwLine = if ($script:demoPassword) { "Password=$($script:demoPassword)" } else { '' }
  $cfg = @"
[Common]
Login=$($script:demoLogin)
$pwLine
Server=$($script:demoServer)
ProxyEnable=0
NewsEnable=0
[Experts]
ExpertsEnable=1
AllowLiveTrading=0
AllowDllImport=0
AllowDllImportExperts=0
[Charts]
Symbol=EURUSD
Period=M1
Symbol=XAUUSD
Period=M5
Symbol=EURUSDm
Period=M1
Symbol=XAUUSDm
Period=M5
MaxBars=100000
$extra
"@
  Set-Content -Path $path -Value $cfg -Encoding ASCII
}

# ---- fresh demo account via MT4 account-opening wizard (UI automation) ----
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
function Get-UI($procId) {
  $rootEl = [System.Windows.Automation.AutomationElement]::RootElement
  $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $procId)
  $wins = $rootEl.FindAll([System.Windows.Automation.TreeScope]::Children, $cond)
  $items = @()
  foreach ($w in $wins) {
    $items += $w
    $desc = $w.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    foreach ($d in $desc) { $items += $d }
  }
  return $items
}
function Dump-UI($items, $stage) {
  Log "UI dump [$stage] elements=$($items.Count)"
  foreach ($el in $items) {
    try {
      $n = $el.Current.Name; $t = $el.Current.ControlType.ProgrammaticName; $c = $el.Current.ClassName; $en = $el.Current.IsEnabled
      if ($t -match 'Button|Edit|CheckBox|ComboBox|RadioButton|Window' -or $n -match '(?i)account|demo|server|login|password|e-?mail|phone|personal|next|finish|name') {
        $safe = $n
        if ($safe -match '(?i)password') { $safe = ($safe -replace '(?i)(password\s*[:=]?\s*)\S+', '$1***') }
        Log "  UI $t class=$c enabled=$en name='$safe'"
      }
    } catch {}
  }
}
function Invoke-El($el) {
  try {
    $pat = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pat)) { $pat.Invoke(); return $true }
    if ($el.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pat)) { $pat.Select(); return $true }
    if ($el.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pat)) { if ($pat.Current.ToggleState -ne 'On') { $pat.Toggle() }; return $true }
    $el.SetFocus(); Start-Sleep -Milliseconds 300
    [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
    return $true
  } catch { Log "invoke failed: $($_.Exception.Message)"; return $false }
}
function Set-ElValue($el, $value) {
  try {
    $pat = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pat)) { $pat.SetValue($value); return $true }
  } catch {}
  try { $el.SetFocus(); Start-Sleep -Milliseconds 200; [System.Windows.Forms.SendKeys]::SendWait('^a'); [System.Windows.Forms.SendKeys]::SendWait($value); return $true } catch { return $false }
}
Add-Type -AssemblyName System.Windows.Forms
$rand = Get-Random -Minimum 100000 -Maximum 999999
$demoName = 'Demo Tester'
$demoEmail = "demo.tester.$rand@example.org"
$demoPhone = "+964770$rand"
Log 'launching MT4 first-run to create fresh demo account (MetaQuotes-Demo)'
$p = Start-Process $terminal -ArgumentList '/portable' -PassThru
$authorized = $false
for ($step = 1; $step -le 16; $step++) {
  Start-Sleep -Seconds 6
  $j = Get-JournalText
  if ($j -match 'authorized on\s+([^\s]+)') { $script:demoServer = $Matches[1].Trim(); $authorized = $true; Log "demo authorized server=$($script:demoServer)"; break }
  if ($p.HasExited) { Log 'terminal exited during demo creation'; break }
  $items = Get-UI $p.Id
  Dump-UI $items "step$step"
  foreach ($el in $items) {
    try {
      $n = $el.Current.Name
      if ($n -match '(?i)login\s*[:=]\s*(\d{5,})') { $script:demoLogin = $Matches[1] }
      if ($n -match '(?i)^password\s*[:=]\s*(\S+)') { $script:demoPassword = $Matches[1] }
      if ($n -match '(?i)server\s*[:=]\s*([A-Za-z0-9\-\.]+)') { $script:demoServer = $Matches[1] }
    } catch {}
  }
  $byName = { param($rx, $typeRx) $items | Where-Object { try { $_.Current.Name -match $rx -and (-not $typeRx -or $_.Current.ControlType.ProgrammaticName -match $typeRx) -and $_.Current.IsEnabled } catch { $false } } | Select-Object -First 1 }
  $serverItem = & $byName 'MetaQuotes-Demo' 'ListItem|Text|TreeItem'
  $edits = @($items | Where-Object { try { $_.Current.ControlType.ProgrammaticName -match 'Edit' -and $_.Current.IsEnabled } catch { $false } })
  $hasForm = ($items | Where-Object { try { $_.Current.Name -match '(?i)e-?mail|phone|personal details|full name' } catch { $false } }).Count -gt 0
  $demoRadio = & $byName 'New demo account' 'RadioButton|Button'
  if ($demoRadio) {
    Log 'selecting New demo account radio'
    Invoke-El $demoRadio | Out-Null; Start-Sleep -Seconds 2
    $items2 = Get-UI $p.Id
    $next = $items2 | Where-Object { try { $_.Current.Name -match '^Next' -and $_.Current.ControlType.ProgrammaticName -match 'Button' } catch { $false } } | Select-Object -First 1
    if ($next) { Log "clicking Next after demo radio enabled=$($next.Current.IsEnabled)"; Invoke-El $next | Out-Null } else { Log 'Next button not found after demo radio' }
    continue
  }
  if ($serverItem) {
    Log 'selecting MetaQuotes-Demo server'
    Invoke-El $serverItem | Out-Null; Start-Sleep -Seconds 2
    $next = & $byName '^Next' 'Button'
    if ($next) { Invoke-El $next | Out-Null }
    continue
  }
  if ($hasForm -and $edits.Count -ge 3) {
    Log "filling demo registration form edits=$($edits.Count)"
    Set-ElValue $edits[0] $demoName | Out-Null
    Set-ElValue $edits[1] $demoEmail | Out-Null
    Set-ElValue $edits[2] $demoPhone | Out-Null
    $checks = @($items | Where-Object { try { $_.Current.ControlType.ProgrammaticName -match 'CheckBox' } catch { $false } })
    foreach ($cb in $checks) { Invoke-El $cb | Out-Null }
    Start-Sleep -Seconds 2
    $items2 = Get-UI $p.Id; Dump-UI $items2 "step$step-form-filled"
    $next = $items2 | Where-Object { try { $_.Current.Name -match '^(Next|Finish)' -and $_.Current.ControlType.ProgrammaticName -match 'Button' -and $_.Current.IsEnabled } catch { $false } } | Select-Object -First 1
    if ($next) { Invoke-El $next | Out-Null } else { Log 'no enabled Next/Finish after form fill' }
    continue
  }
  $finish = & $byName '^Finish' 'Button'
  if ($finish) { Log 'clicking Finish'; Invoke-El $finish | Out-Null; continue }
  $openBtn = & $byName '(?i)open.*(demo|an account)|new account' 'Button|MenuItem|Text'
  if ($openBtn) { Log "clicking open-account control: $($openBtn.Current.Name)"; Invoke-El $openBtn | Out-Null; continue }
  $next = & $byName '^Next' 'Button'
  if ($next) { Log 'clicking Next'; Invoke-El $next | Out-Null; continue }
  $search = $edits | Select-Object -First 1
  if ($search -and $step -le 3) { Log 'typing MetaQuotes-Demo into server search'; Set-ElValue $search 'MetaQuotes-Demo' | Out-Null; continue }
  Log 'no actionable UI element this step'
}
if (-not $authorized) {
  for ($i = 0; $i -lt 6; $i++) {
    Start-Sleep -Seconds 5
    $j = Get-JournalText
    if ($j -match 'authorized on\s+([^\s]+)') { $script:demoServer = $Matches[1].Trim(); $authorized = $true; break }
  }
}
foreach ($ini in @((Join-Path $mt4 'config\accounts.ini'), (Join-Path $mt4 'config\terminal.ini'))) {
  if (Test-Path $ini) {
    $txt = Get-Content $ini -Raw -ErrorAction SilentlyContinue
    if (-not $script:demoLogin -and $txt -match '(?im)^Login=(\d+)') { $script:demoLogin = $Matches[1] }
    if (-not $script:demoServer -and $txt -match '(?im)^Server=(.+)$') { $script:demoServer = $Matches[1].Trim() }
  }
}
Log "demo result authorized=$authorized server=$($script:demoServer) login_set=$([bool]$script:demoLogin) password_set=$([bool]$script:demoPassword)"
if ($authorized) { Start-Sleep -Seconds 25 }
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Get-Process terminal -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
if (-not $authorized) {
  Set-Content -Path (Join-Path $results 'mt4-journal-redacted.log') -Value (Redact (Get-JournalText)) -Encoding UTF8
  throw 'fresh MT4 demo creation/login failed; see UI dump in run-log.txt'
}
$usedServer = $script:demoServer

# ---- discover symbol suffix from history ----
function Discover-Symbol($base, $fallback) {
  $histRoot = Join-Path $mt4 'history'
  if (Test-Path $histRoot) {
    $names = @(Get-ChildItem $histRoot -Recurse -Filter '*.hst' -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName -replace '\d+$','' } | Where-Object { $_ -like "$base*" } | Sort-Object Length | Select-Object -Unique)
    if ($names.Count -gt 0) { return $names[0] }
  }
  return $fallback
}
$suffix = if ($usedServer -match 'Exness') { 'm' } else { '' }
$eur = Discover-Symbol 'EURUSD' "EURUSD$suffix"
$xau = Discover-Symbol 'XAUUSD' "XAUUSD$suffix"
Log "symbols: EUR=$eur (M1) XAU=$xau (M5)"
$symbols = @(@{sym=$eur; period='M1'}, @{sym=$xau; period='M5'})

# ---- tester runs ----
$csvCount = 0
foreach ($ind in $indicators) {
  if (-not $ind.path) { Log "skip $($ind.label): file missing"; continue }
  foreach ($s in $symbols) {
    $label = $ind.label; $sym = $s.sym; $per = $s.period
    Log "=== TESTER $label ($($ind.name)) $sym $per $FromDate..$ToDate every-tick ==="
    $setPath = Join-Path $presetDir 'probe.set'
    Set-Content -Path $setPath -Value "IndicatorName=Audit\$($ind.name)`r`nInpLabel=$label" -Encoding ASCII
    $extra = @"
[Tester]
Expert=ProbeEA
ExpertParameters=probe.set
Symbol=$sym
Period=$per
Optimization=0
Model=0
FromDate=$FromDate
ToDate=$ToDate
Visual=0
Report=report_${label}_${sym}_${per}
ReplaceReport=1
ShutdownTerminal=1
"@
    $cfgPath = Join-Path $work 'tester.ini'
    Write-Config $cfgPath $extra
    $csvName = "probe_${label}_${sym}_$(if($per -eq 'M1'){1}else{5}).csv"
    foreach ($d in @((Join-Path $mt4 'MQL4\Files'), (Join-Path $mt4 'tester\files'))) {
      $old = Join-Path $d $csvName
      if (Test-Path $old) { Remove-Item $old -Force }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $tp = Start-Process $terminal -ArgumentList '/portable', "/config:$cfgPath" -PassThru
    $timeoutSec = 1200
    while (-not $tp.HasExited -and $sw.Elapsed.TotalSeconds -lt $timeoutSec) { Start-Sleep -Seconds 10; $tp.Refresh() }
    if (-not $tp.HasExited) { Log "tester timeout ${timeoutSec}s; killing terminal"; Stop-Process -Id $tp.Id -Force -ErrorAction SilentlyContinue; Get-Process terminal -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
    $sw.Stop()
    Log "tester $label $sym $per finished in $([int]$sw.Elapsed.TotalSeconds)s exit=$($tp.ExitCode)"
    Start-Sleep -Seconds 3
    $found = $null
    foreach ($d in @((Join-Path $mt4 'tester\files'), (Join-Path $mt4 'MQL4\Files'))) {
      $c = Join-Path $d $csvName
      if (Test-Path $c) { $found = $c; break }
    }
    if ($found) {
      $dest = Join-Path $results $csvName
      Copy-Item $found $dest -Force
      $lines = (Get-Content $dest | Measure-Object -Line).Lines
      Log "csv $csvName lines=$lines bytes=$((Get-Item $dest).Length)"
      $csvCount++
      $py = (Get-Command python -ErrorAction SilentlyContinue).Source
      if (-not $py) { $py = (Get-Command python3 -ErrorAction SilentlyContinue).Source }
      if ($py) {
        $out = & $py (Join-Path $auditDir 'analyze.py') $dest 2>&1 | Out-String
        Log "analysis $label $sym ${per}:`n$out"
      } else { Log 'python not found; analysis skipped' }
    } else {
      Log "NO CSV for $label $sym $per"
      $tail = Redact ((Get-JournalText) -split "`n" | Select-Object -Last 25 | Out-String)
      Log "journal tail:`n$tail"
    }
  }
}

# ---- aggregate + redacted logs + step summary ----
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if ($py) {
  $agg = & $py (Join-Path $auditDir 'analyze.py') aggregate $results 2>&1 | Out-String
  Set-Content -Path (Join-Path $results 'AGGREGATE.json') -Value $agg -Encoding UTF8
  Log "AGGREGATE:`n$agg"
}
Set-Content -Path (Join-Path $results 'mt4-journal-redacted.log') -Value (Redact (Get-JournalText)) -Encoding UTF8
Log "done batch=$Batch csv_files=$csvCount server=$usedServer symbols=$eur/$xau"
if ($env:GITHUB_STEP_SUMMARY) {
  $summaries = Get-ChildItem $results -Filter '*.summary.json' -ErrorAction SilentlyContinue | ForEach-Object { "### $($_.Name)`n``````json`n$(Get-Content $_.FullName -Raw)`n``````" }
  Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value "## MT4 indicator audit batch $Batch`n- server: $usedServer (fresh demo, DLL off, live trading off)`n- symbols: $eur M1, $xau M5, tester $FromDate..$ToDate every tick`n- csv files: $csvCount`n$($summaries -join "`n")"
}
if ($csvCount -eq 0) { throw 'no probe CSV produced' }
