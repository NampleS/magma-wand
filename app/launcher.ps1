# Magma Extension - 앱 실행기 (자동 업데이트되는 부분)
# 하는 일:
#  1) Magma 앱을 "원격 연결 포트"(이 컴퓨터 안에서만 열림)를 켠 채로 연다
#  2) 앱 안의 magma.com 화면마다 마법봉(wand.js)을 넣는다. 새 버전이 오면 새로고침 없이 바꿔 끼운다
#  3) Magma 바로가기들이 이 실행기를 거치도록 고친다 (-Repair)
param([switch]$Repair)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Cache = $PSScriptRoot
$Root = Split-Path $Cache -Parent
$LogPath = Join-Path $Root 'launcher.log'

function Write-Log($msg) {
  try {
    if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt 512KB) { Remove-Item $LogPath -Force }
    Add-Content -Path $LogPath -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $msg) -Encoding UTF8
  } catch { }
}

function Get-Config {
  $p = Join-Path $Root 'config.json'
  $cfg = [ordered]@{ base = 'https://github.com/NampleS/magma-wand/releases/latest/download/'; port = 39271; magma = ''; checkMinutes = 1 }
  if (Test-Path $p) {
    $j = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($k in @('base', 'port', 'magma', 'checkMinutes')) { if ($j.$k) { $cfg[$k] = $j.$k } }
  }
  return $cfg
}
$Cfg = Get-Config
$Port = [int]$Cfg.port
# run.vbs를 부르는 인자: //B = 조용히(run.vbs가 없어져도 오류 창을 띄우지 않음)
$VbsArgs = '//B //NoLogo "' + (Join-Path $Root 'run.vbs') + '"'

# ---------------- Magma 찾기 ----------------
function Find-Magma {
  if ($Cfg.magma -and (Test-Path $Cfg.magma)) { return $Cfg.magma }
  $cands = @(Join-Path $env:LOCALAPPDATA 'Programs\magma-app\Magma.exe')
  foreach ($hive in @('HKCU:', 'HKLM:')) {
    $keys = Get-ChildItem "$hive\Software\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue
    foreach ($k in $keys) {
      $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
      if ($p.DisplayName -like 'Magma*' -and $p.InstallLocation) { $cands += (Join-Path $p.InstallLocation 'Magma.exe') }
    }
  }
  foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
  return $null
}

# Magma 앱이 지워졌는지: 실행 파일도, 앱 목록(제거 정보)도 없을 때만 (업데이트로 잠깐 파일이 바뀌는 때와 구별)
function Test-MagmaGone {
  if (Find-Magma) { return $false }
  foreach ($hive in @('HKCU:', 'HKLM:')) {
    foreach ($k in Get-ChildItem "$hive\Software\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue) {
      $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
      if ($p.DisplayName -like 'Magma*' -and $p.DisplayName -ne 'Magma Extension') { return $false }
    }
  }
  return $true
}
# Magma 앱만 지웠으면(웹에서만 쓰는 사람) 앱 바로가기·자동 실행 연결만 정리한다.
# 웹(크롬) 확장 폴더와 로그인 때 업데이트 확인은 그대로 둔다 → 웹에서는 계속 쓸 수 있다.
function Unlink-App {
  # 실행기와 같은 업데이트로 받은 cache 쪽을 먼저 쓴다. '앱 연결만' 기능이 없는 예전 파일이면(전부 지워 버리므로) 부르지 않는다
  $un = @((Join-Path $Cache 'uninstall.ps1'), (Join-Path $Root 'uninstall.ps1')) |
    Where-Object { (Test-Path $_) -and (Select-String -Path $_ -Pattern 'AppOnly' -SimpleMatch -Quiet) } | Select-Object -First 1
  if (-not $un) { Write-Log '앱 연결 정리 건너뜀: 새 제거 도구 없음'; return }
  Write-Log 'Magma 앱이 지워짐 → 앱 바로가기·자동 실행 연결만 정리 (웹 확장은 유지)'
  try { & $un -AppOnly -Quiet -Root $Root } catch { Write-Log "앱 연결 정리 실패: $_" }
}

# ---------------- 바로가기 고치기 ----------------
function Get-ShortcutDirs {
  if ($env:MAGMAWAND_SHORTCUT_DIRS) { return $env:MAGMAWAND_SHORTCUT_DIRS -split ';' | Where-Object { Test-Path $_ } } # 시험용
  $dirs = @(
    [Environment]::GetFolderPath('Desktop'),
    [Environment]::GetFolderPath('Programs'),
    (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'),
    (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch')
  )
  return $dirs | Where-Object { $_ -and (Test-Path $_) }
}

function Repair-Shortcuts($magmaExe) {
  if (-not $magmaExe) { return }
  $shell = New-Object -ComObject WScript.Shell
  $vbs = Join-Path $Root 'run.vbs'
  $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
  $backupPath = Join-Path $Root 'shortcuts-backup.json'
  $backup = @{}
  if (Test-Path $backupPath) {
    $b = Get-Content $backupPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($pr in $b.PSObject.Properties) { $backup[$pr.Name] = $pr.Value }
  }
  $changed = $false
  foreach ($dir in Get-ShortcutDirs) {
    foreach ($lnk in Get-ChildItem -Path $dir -Filter '*.lnk' -Recurse -Depth 2 -ErrorAction SilentlyContinue) {
      try {
        $s = $shell.CreateShortcut($lnk.FullName)
        $isMagma = $s.TargetPath -and ([IO.Path]::GetFileName($s.TargetPath) -ieq 'Magma.exe')
        # 다른(옛) 설치 위치의 마법봉을 가리키는 바로가기도 지금 위치로 다시 연결
        # (예전 형식 = //B 없이 run.vbs → run.vbs가 없어지면 '스크립트 파일을 찾을 수 없음' 창이 떴음)
        $isStale = $s.TargetPath -and ([IO.Path]::GetFileName($s.TargetPath) -ieq 'wscript.exe') -and
          ($s.Arguments -like '*run.vbs*') -and ($s.Arguments -ne $VbsArgs) -and ($s.IconLocation -like '*Magma.exe*')
        if ($isMagma -or $isStale) {
          if ($isMagma) {
            $backup[$lnk.FullName] = @{ target = $s.TargetPath; args = $s.Arguments; icon = $s.IconLocation; dir = $s.WorkingDirectory }
          } elseif (-not $backup.ContainsKey($lnk.FullName)) {
            $backup[$lnk.FullName] = @{ target = $magmaExe; args = ''; icon = ''; dir = (Split-Path $magmaExe -Parent) }
          }
          $s.TargetPath = $wscript
          $s.Arguments = $VbsArgs
          $s.IconLocation = "$magmaExe,0"
          $s.WorkingDirectory = Split-Path $magmaExe -Parent
          $s.Save()
          $changed = $true
          Write-Log "바로가기 연결: $($lnk.FullName)"
        }
      } catch { Write-Log "바로가기 실패: $($lnk.FullName) $_" }
    }
  }
  if ($changed) { ($backup | ConvertTo-Json -Depth 4) | Set-Content -Path $backupPath -Encoding UTF8 }
  try { Repair-RunKey $magmaExe } catch { Write-Log "자동 실행 고치기 실패: $_" }
}

# Magma의 'Windows 시작 때 자동 실행'(HKCU Run의 Magma.exe)도 실행기를 거치게 한다.
# 그대로 두면 로그인 때 Magma가 원격 연결 포트 없이 켜져 Magma Extension이 안 들어간다(2026-11-30 실제 사례).
# 원래 값은 run-backup.json에 남겨 제거할 때 되돌린다.
function Repair-RunKey($magmaExe) {
  if ($env:MAGMAWAND_SHORTCUT_DIRS) { return } # 시험 중에는 실제 시작 프로그램을 건드리지 않음
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
  $props = Get-ItemProperty $key -ErrorAction SilentlyContinue
  if (-not $props) { return }
  $vbs = Join-Path $Root 'run.vbs'
  $want = '"' + (Join-Path $env:WINDIR 'System32\wscript.exe') + '" ' + $VbsArgs
  $backupPath = Join-Path $Root 'run-backup.json'
  $backup = @{}
  if (Test-Path $backupPath) {
    $b = Get-Content $backupPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($pr in $b.PSObject.Properties) { $backup[$pr.Name] = $pr.Value }
  }
  $changed = $false
  foreach ($pr in $props.PSObject.Properties) {
    if ($pr.Name -like 'PS*' -or -not ($pr.Value -is [string])) { continue }
    $v = $pr.Value.Trim()
    $exe = if ($v.StartsWith('"')) { $v.Substring(1, [Math]::Max(0, $v.IndexOf('"', 1) - 1)) } else { ($v -split '\s+')[0] }
    # 예전 형식(//B 없음)으로 걸어 둔 값은 조용한 형식으로만 바꾼다 (백업은 그대로)
    if ($v -match 'run\.vbs' -and $v -match 'MagmaWand') { if ($v -ne $want) { Set-ItemProperty -Path $key -Name $pr.Name -Value $want; Write-Log "자동 실행 조용한 형식: $($pr.Name)" }; continue }
    if ([IO.Path]::GetFileName($exe) -ine 'Magma.exe') { continue }
    $backup[$pr.Name] = $pr.Value
    Set-ItemProperty -Path $key -Name $pr.Name -Value $want
    $changed = $true
    Write-Log "자동 실행 연결: $($pr.Name)"
  }
  if ($changed) { ($backup | ConvertTo-Json -Depth 3) | Set-Content -Path $backupPath -Encoding UTF8 }
}

# Magma 본 프로세스(창 주인)가 원격 연결 포트 없이 켜졌는지, 켜진 지 얼마나 됐는지
function Get-MagmaMain {
  Get-CimInstance Win32_Process -Filter "Name='Magma.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and $_.CommandLine -notmatch '--type=' } | Select-Object -First 1
}
function Test-LauncherRunning {
  $m = $null
  if ([Threading.Mutex]::TryOpenExisting('Local\MagmaWandLauncher', [ref]$m)) { $m.Dispose(); return $true }
  return $false
}

# ---------------- 업데이트 ----------------
function Update-Files {
  $vurl = $Cfg.base + 'version.json?t=' + [DateTime]::UtcNow.Ticks
  $raw = (Invoke-WebRequest -Uri $vurl -TimeoutSec 10 -UseBasicParsing).Content
  if ($raw -is [byte[]]) { $raw = [Text.Encoding]::UTF8.GetString($raw) }
  $remote = $raw | ConvertFrom-Json
  $incoming = Join-Path $Cache 'incoming'
  New-Item -ItemType Directory -Force -Path $incoming | Out-Null
  $got = @()
  foreach ($name in $remote.files.PSObject.Properties.Name) {
    $want = [string]$remote.files.$name
    $dest = Join-Path $Cache $name
    if ((Test-Path $dest) -and ((Get-FileHash $dest -Algorithm SHA256).Hash -eq $want)) { continue }
    $tmp = Join-Path $incoming $name
    Invoke-WebRequest -Uri ($Cfg.base + $name) -OutFile $tmp -TimeoutSec 60 -UseBasicParsing
    if ((Get-FileHash $tmp -Algorithm SHA256).Hash -ne $want) { throw "받은 파일이 손상됐어요: $name" }
    $got += $name
  }
  foreach ($name in $got) { Move-Item -Force (Join-Path $incoming $name) (Join-Path $Cache $name) }
  [IO.File]::WriteAllText((Join-Path $Cache 'version.json'), $raw, (New-Object Text.UTF8Encoding $false))
  if ($got.Count) { Write-Log "업데이트: v$($remote.version) ($($got -join ', '))" }
  return $remote.version
}

# 받아 둔 크롬 확장 묶음(zip)이 바뀌었으면 설치 폴더의 확장도 새로 풀어 둔다 (크롬을 다시 켜면 적용)
function Sync-ChromeExtension {
  $zip = Join-Path $Cache 'magma-wand-chrome.zip'
  if (-not (Test-Path $zip)) { return }
  $ext = Join-Path $Root 'chrome-extension'
  $mark = Join-Path $Root 'chrome-extension.sha'
  $h = (Get-FileHash $zip -Algorithm SHA256).Hash
  if ((Test-Path $mark) -and ((Get-Content $mark -Raw).Trim() -eq $h) -and (Test-Path $ext)) { return }
  $tmp = Join-Path $Root 'chrome-extension.new'
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  Expand-Archive -Path $zip -DestinationPath $tmp -Force
  if (Test-Path $ext) { Remove-Item -Recurse -Force $ext }
  Move-Item $tmp $ext
  Set-Content -Path $mark -Value $h -Encoding ASCII
  Write-Log "크롬 확장 폴더 갱신"
}

# 이름 바꾸기(마법봉 → Magma Extension): 예전에 설치한 컴퓨터도 앱 목록·바로가기 이름을 새 이름으로
function Update-Branding {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\MagmaWand'
  if ((Test-Path $key) -and ((Get-ItemProperty $key -ErrorAction SilentlyContinue).DisplayName -ne 'Magma Extension')) {
    Set-ItemProperty $key DisplayName 'Magma Extension'; Write-Log '앱 목록 이름 → Magma Extension'
  }
  foreach ($pair in @(
      @([Environment]::GetFolderPath('Startup'), 'Magma 마법봉 (업데이트 확인).lnk', 'Magma Extension (업데이트 확인).lnk'),
      @([Environment]::GetFolderPath('Programs'), 'Magma (마법봉).lnk', 'Magma (Extension).lnk'))) {
    $old = Join-Path $pair[0] $pair[1]; $new = Join-Path $pair[0] $pair[2]
    if ((Test-Path -LiteralPath $old) -and -not (Test-Path -LiteralPath $new)) { Rename-Item -LiteralPath $old -NewName $pair[2]; Write-Log "바로가기 이름 → $($pair[2])" }
  }
  # 로그인 때 도는 바로가기도 조용한 형식(//B)으로: 폴더가 지워져도 '스크립트 파일을 찾을 수 없음' 창이 안 뜨게
  $st = Join-Path ([Environment]::GetFolderPath('Startup')) 'Magma Extension (업데이트 확인).lnk'
  if (Test-Path -LiteralPath $st) {
    $sh = New-Object -ComObject WScript.Shell; $s = $sh.CreateShortcut($st)
    if ($s.Arguments -ne ($VbsArgs + ' /repair')) { $s.TargetPath = (Join-Path $env:WINDIR 'System32\wscript.exe'); $s.Arguments = $VbsArgs + ' /repair'; $s.Save(); Write-Log '시작 프로그램 바로가기 조용한 형식' }
  }
  # 제거 도구도 새 이름을 알게 (예전·새 이름 바로가기 모두 지움)
  $un = Join-Path $Cache 'uninstall.ps1'; $unRoot = Join-Path $Root 'uninstall.ps1'
  if ((Test-Path $un) -and (-not (Test-Path $unRoot) -or (Get-FileHash $un).Hash -ne (Get-FileHash $unRoot).Hash)) { Copy-Item $un $unRoot -Force }
}

function Get-LocalVersion {
  $p = Join-Path $Cache 'version.json'
  if (Test-Path $p) { return (Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json).version }
  return ''
}

# ---------------- 원격 연결(CDP) ----------------
$CT = [Threading.CancellationToken]::None

function Receive-Ws($ws, [datetime]$deadline) {
  $buf = New-Object byte[] 65536
  $ms = New-Object IO.MemoryStream
  do {
    $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $buf)
    $t = $ws.ReceiveAsync($seg, $CT)
    $remain = [int][Math]::Max(1, ($deadline - (Get-Date)).TotalMilliseconds)
    if (-not $t.Wait($remain)) { return $null }
    $r = $t.Result
    $ms.Write($buf, 0, $r.Count)
  } while (-not $r.EndOfMessage)
  return [Text.Encoding]::UTF8.GetString($ms.ToArray())
}

# 명령 여러 개를 차례로 보내고 각 응답을 돌려준다
function Invoke-Cdp([string]$wsUrl, [object[]]$commands, [int]$timeoutMs = 8000) {
  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  try {
    if (-not $ws.ConnectAsync([Uri]$wsUrl, $CT).Wait($timeoutMs)) { throw '연결 시간 초과' }
    $out = @()
    $id = 0
    foreach ($c in $commands) {
      $id++
      $json = @{ id = $id; method = $c.method; params = $c.params } | ConvertTo-Json -Compress -Depth 8
      $bytes = [Text.Encoding]::UTF8.GetBytes($json)
      $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $bytes)
      $ws.SendAsync($seg, [Net.WebSockets.WebSocketMessageType]::Text, $true, $CT).Wait()
      $deadline = (Get-Date).AddMilliseconds($timeoutMs)
      $resp = $null
      while ($true) {
        $m = Receive-Ws $ws $deadline
        if ($null -eq $m) { break }
        $o = $m | ConvertFrom-Json
        if ($o.id -eq $id) { $resp = $o; break }
      }
      $out += , $resp
    }
    try { $ws.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure, '', $CT).Wait(1500) | Out-Null } catch { }
    return , $out
  } finally { $ws.Dispose() }
}

function Get-Targets {
  try { return Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/list" -TimeoutSec 2 -UseBasicParsing } catch { return $null }
}

# ---------------- 광고 숨기기 (adblock.js, 이 확장의 코드) ----------------
# 예전에는 크롬에 설치된 'Better Magma' 확장의 코드를 빌려 썼다. 이제는 같은 방식으로 직접 만든 adblock.js를 쓴다(v0.56).
# 켜고 끄기는 Magma 화면의 Window 메뉴 → '광고 숨기기'(끄면 localStorage magmaWand.adblock = '0'), 기본은 켜짐.
# 이 코드는 페이지가 시작되기 전에 들어가야 제대로 동작하므로, 화면(타깃)마다 연결을 열어 둔 채
# '새 문서마다 실행' 스크립트로 등록한다. 연결을 닫으면 등록이 풀리므로 Magma가 켜져 있는 동안 유지한다.
function Load-Adblock {
  $p = Join-Path $Cache 'adblock.js'
  if (-not (Test-Path $p)) { return $null }
  return [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
}
$AdSrc = $null
$Persist = @{}   # 타깃 id → 열어 둔 연결
$StartedAt = $null; $Reloaded = @{}
function Ensure-StartScript($t) {
  if (-not $AdSrc) { return }
  $p = $Persist[$t.id]
  if ($p -and $p.ws.State -eq [Net.WebSockets.WebSocketState]::Open) { return }
  # 켜져 있는지 확인 (기본 켜짐, 사용자가 끈 경우만 '0')
  $expr = "(function(){try{return localStorage.getItem('magmaWand.adblock')!=='0'}catch(e){return true}})()"
  $adOn = $false
  try { $r = Invoke-Cdp $t.webSocketDebuggerUrl @(@{ method = 'Runtime.evaluate'; params = @{ expression = $expr; returnByValue = $true } }) 3000; $adOn = ($r[0].result.result.value -eq $true) } catch { }
  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  if (-not $ws.ConnectAsync([Uri]$t.webSocketDebuggerUrl, $CT).Wait(4000)) { $ws.Dispose(); return }
  $id = 0
  # '새 문서마다 실행' 등록은 Page 기능이 켜져 있어야 동작하고, 끄면 풀린다(실측). 그래서 켜 둔 채 유지한다.
  foreach ($c in @(
      @{ method = 'Page.enable'; params = @{} },
      @{ method = 'Page.addScriptToEvaluateOnNewDocument'; params = @{ source = $AdSrc } },
      @{ method = 'Runtime.evaluate'; params = @{ expression = $AdSrc } })) {
    $id++
    $json = @{ id = $id; method = $c.method; params = $c.params } | ConvertTo-Json -Compress -Depth 8
    $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, [Text.Encoding]::UTF8.GetBytes($json))
    $ws.SendAsync($seg, [Net.WebSockets.WebSocketMessageType]::Text, $true, $CT).Wait()
  }
  # 실행기가 방금 Magma를 열었다면(아직 그림을 그리기 전) 한 번 새로고침해서 처음부터 적용
  # (첫 화면이 등록보다 먼저 떠 버리면 광고 칸 자리가 화면 배치에 남는다)
  # 광고 숨기기를 켠 경우에만 (꺼져 있으면 새로고침할 이유가 없음)
  if ($adOn -and $script:StartedAt -and ((Get-Date) - $script:StartedAt).TotalSeconds -lt 30 -and -not $script:Reloaded.ContainsKey($t.id)) {
    $script:Reloaded[$t.id] = $true
    $id++
    $json = @{ id = $id; method = 'Page.reload'; params = @{} } | ConvertTo-Json -Compress
    $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, [Text.Encoding]::UTF8.GetBytes($json))
    $ws.SendAsync($seg, [Net.WebSockets.WebSocketMessageType]::Text, $true, $CT).Wait()
    Write-Log '광고 숨기기 적용을 위해 첫 화면 한 번 새로고침'
  }
  $Persist[$t.id] = @{ ws = $ws; task = $null; buf = (New-Object byte[] 65536) }
  Drain-Persist
  Write-Log "광고 숨기기 등록: $($t.url)"
}
# 켜 둔 Page 기능이 보내는 알림 메시지를 계속 비워 준다 (안 읽으면 메모리에 쌓임)
function Drain-Persist {
  foreach ($k in @($Persist.Keys)) {
    $p = $Persist[$k]
    try {
      for ($n = 0; $n -lt 2000; $n++) {
        if ($p.task -and -not $p.task.IsCompleted) { break }
        if ($p.task -and ($p.task.IsFaulted -or $p.task.IsCanceled -or $p.task.Result.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close)) { throw 'closed' }
        $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $p.buf)
        $p.task = $p.ws.ReceiveAsync($seg, $CT)
      }
    } catch {
      try { $p.ws.Dispose() } catch { }
      $Persist.Remove($k)
    }
  }
}
function Close-Persist {
  foreach ($p in $Persist.Values) { try { $p.ws.Dispose() } catch { } }
  $Persist.Clear()
}

$WandSrc = $null; $WandVer = $null
function Load-Wand {
  $p = Join-Path $Cache 'wand.js'
  $script:WandSrc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
  $script:WandVer = Get-LocalVersion
}

function Sync-Target($t) {
  # 끝까지 시작된(ready) 경우만 '들어 있음'으로 본다 (시작하다 멈췄으면 다시 넣음)
  $check = @{ method = 'Runtime.evaluate'; params = @{ expression = "(window.__magmaWand && window.__magmaWand.ready && window.__magmaWand.version) || ''"; returnByValue = $true } }
  $r = Invoke-Cdp $t.webSocketDebuggerUrl @($check) 4000
  $have = $r[0].result.result.value
  if ($have -eq $WandVer) { return }
  # 화면에 이미 더 높은 버전이 들어 있으면(시험용 등) 넣지 않는다 — 넣어도 옛 버전은 스스로 물러나서 1.5초마다 헛되이 다시 넣게 됨
  if ($have -match '^\d+\.\d+\.\d+$') { try { if ([version]$have -gt [version]$WandVer) { return } } catch { } }
  # 아직 없거나 옛 버전이면 넣는다 (wand.js가 옛 버전을 스스로 걷어낸다)
  $inject = @{ method = 'Runtime.evaluate'; params = @{ expression = $WandSrc } }
  Invoke-Cdp $t.webSocketDebuggerUrl @($inject) 8000 | Out-Null
  Write-Log "마법봉 넣음 v$WandVer ($have → $WandVer) $($t.url)"
}

# ---------------- 창 띄우기 ----------------
# 확인 창이 다른 창 뒤에 숨지 않게: 화면 밖의 아주 작은 '맨 위' 창을 실제로 띄워 주인으로 삼는다 (안 띄운 주인 창이면 뒤에 숨는 일이 있었음)
# 작업 표시줄 버튼도 둔다: '바탕 화면 보기' 등으로 함께 최소화되면 버튼이 없어 다시 꺼낼 수 없었다
# (2026-11-30 실제 사례: 확인 창이 최소화된 채 몇 시간 동안 대답을 기다림)
function New-Owner {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $o = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $true; Text = 'Magma Extension'; StartPosition = 'Manual'; Location = (New-Object System.Drawing.Point(-3000, -3000)); Size = (New-Object System.Drawing.Size(1, 1)); FormBorderStyle = 'None' }
  try { if ($magma) { $o.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($magma) } } catch { }
  $o.Show(); $o.Activate()
  return $o
}
function Ask-YesNo($text) {
  Add-Type -AssemblyName System.Windows.Forms
  $owner = New-Owner
  $r = [System.Windows.Forms.MessageBox]::Show($owner, $text, 'Magma Extension',
    [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
  $owner.Dispose()
  return ($r -eq [System.Windows.Forms.DialogResult]::Yes)
}
function Show-Info($text) {
  Add-Type -AssemblyName System.Windows.Forms
  $owner = New-Owner
  [System.Windows.Forms.MessageBox]::Show($owner, $text, 'Magma Extension') | Out-Null
  $owner.Dispose()
}

function Test-MagmaRunning { return [bool](Get-Process -Name 'Magma' -ErrorAction SilentlyContinue) }
# Magma 끄기: 새 Magma는 창을 닫아도 뒤에서 계속 돈다 → 정상 종료를 청한 뒤 안 꺼지면 강제로.
# taskkill이 내는 경고(stderr)는 PowerShell 5.1에서 오류로 바뀌어 실행기가 멈췄다($ErrorActionPreference Stop) → 경고는 무시.
function Stop-Magma {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try {
    & cmd.exe /c "taskkill /IM Magma.exe >nul 2>&1"
    for ($i = 0; $i -lt 12 -and (Test-MagmaRunning); $i++) { Start-Sleep -Milliseconds 250 }
    if (Test-MagmaRunning) { & cmd.exe /c "taskkill /IM Magma.exe /F >nul 2>&1" }
    for ($i = 0; $i -lt 20 -and (Test-MagmaRunning); $i++) { Start-Sleep -Milliseconds 250 }
    Start-Sleep -Milliseconds 500
  } finally { $ErrorActionPreference = $old }
}
function Test-Port { return $null -ne (Get-Targets) }

# 방금(25초 안) 실행기 없이(포트 없이) 켜진 Magma가 있으면 그 본 프로세스를 돌려준다 (아직 그림을 그리기 전이라 다시 열어도 됨)
function Get-FreshBareMagma {
  $p = Get-Process -Name 'Magma' -ErrorAction SilentlyContinue | Sort-Object StartTime | Select-Object -First 1
  if (-not $p) { return $null }
  try { if (((Get-Date) - $p.StartTime).TotalSeconds -gt 25) { return $null } } catch { return $null }
  $mm = Get-MagmaMain
  if (-not $mm -or $mm.CommandLine -match 'remote-debugging-port') { return $null }
  return $mm
}
# 지켜보기: Magma가 실행기 없이(작업 표시줄·시작 메뉴·자동 실행·Magma 업데이트 등) 켜지면, 켜진 직후에 실행기로 다시 연다.
# 실행기가 돌고 있지 않을 때만(로그인 때, 또는 Magma를 끈 뒤) 한 개만 돈다. 2초마다 프로세스 이름만 보는 가벼운 확인.
function Watch-Magma {
  $wc = $false
  $wm = New-Object Threading.Mutex($true, 'Local\MagmaWandWatcher', [ref]$wc)
  if (-not $wc) { $wm.Dispose(); return }
  Write-Log '지켜보기 시작'
  $tick = 0; $goneOnce = $false
  try {
    while ($true) {
      Start-Sleep -Seconds 2
      if ((++$tick % 300) -eq 0) {   # 10분마다
        if (Test-MagmaGone) { if ($goneOnce) { Unlink-App; break }; $goneOnce = $true } else { $goneOnce = $false }
      }
      $vbs = Join-Path $Root 'run.vbs'
      if (-not (Test-Path $vbs)) { break }   # 제거됨
      if (Test-LauncherRunning) { continue }
      if (-not (Get-FreshBareMagma)) { continue }
      Write-Log 'Magma가 실행기 없이 켜짐 → 실행기로 다시 열기'
      Stop-Magma
      Start-Process -FilePath (Join-Path $env:WINDIR 'System32\wscript.exe') -ArgumentList $VbsArgs
      for ($i = 0; $i -lt 30 -and -not (Test-LauncherRunning); $i++) { Start-Sleep -Seconds 1 }
    }
  } finally { $wm.ReleaseMutex(); $wm.Dispose() }
}

# ================= 실행 =================
$magma = Find-Magma

if ($Repair) {
  # 로그인할 때 한 번: 업데이트 확인 + Magma 업데이트로 원래대로 돌아간 바로가기 다시 연결
  $appGone = $false
  if (Test-MagmaGone) { Start-Sleep -Seconds 60; $appGone = Test-MagmaGone }
  try { Update-Files | Out-Null } catch { Write-Log "업데이트 확인 실패: $_" }
  try { Sync-ChromeExtension } catch { Write-Log "크롬 확장 갱신 실패: $_" }
  try { Update-Branding } catch { Write-Log "이름 바꾸기 실패: $_" }
  if ($appGone) { Unlink-App; exit 0 }   # 앱 없이 웹에서만 쓰는 경우: 업데이트만 하고 끝 (지켜보기 없음)
  Repair-Shortcuts $magma
  # 로그인 때 Magma가 스스로(자동 실행) 포트 없이 막 켜졌으면: 아직 아무것도 안 했을 때라 묻지 않고 실행기로 다시 연다
  try {
    $mm = Get-MagmaMain
    if ($mm -and $mm.CommandLine -notmatch 'remote-debugging-port' -and -not (Test-LauncherRunning)) {
      $age = ((Get-Date) - $mm.CreationDate).TotalMinutes
      $up = ((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalMinutes
      if ($age -lt 3 -and $up -lt 15) {
        Write-Log 'Magma가 로그인 때 실행기 없이 켜짐 → 실행기로 다시 열기'
        Stop-Magma
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\wscript.exe') -ArgumentList $VbsArgs
      }
    }
  } catch { Write-Log "로그인 때 다시 열기 실패: $_" }
  try { Watch-Magma } catch { Write-Log "지켜보기 멈춤: $_" }
  exit 0
}

if (-not $magma) {
  # 앱을 지운 뒤 남은 바로가기로 열었을 때: 연결을 정리하고 웹 Magma를 연다 (웹 확장은 그대로)
  if (Test-MagmaGone) { Unlink-App; Start-Process 'https://magma.com/'; exit 0 }
  Show-Info "Magma 앱을 찾지 못했어요.`nMagma를 설치한 뒤 다시 실행해 주세요."; exit 1
}

# 실행기는 하나만
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Local\MagmaWandLauncher', [ref]$created)
if (-not $created) {
  # 이미 실행기가 돌고 있음. Magma가 꺼져 있으면(실행기가 'Magma를 끈 뒤 2분 지켜보기' 중) 포트를 켠 채 연다
  # → 돌고 있던 실행기가 이어받는다. (예전: 포트 없이 열어서 Magma Extension이 안 붙었음, 2026-12-09 친구 PC)
  if (Test-Port) { Start-Process -FilePath $magma }   # 이미 연결돼 있음 → 창만 앞으로
  elseif (-not (Test-MagmaRunning)) { Write-Log 'Magma 다시 열기(실행기 대기 중)'; Start-Process -FilePath $magma -ArgumentList @("--remote-debugging-port=$Port", '--remote-debugging-address=127.0.0.1') }
  exit 0
}

try {
  try { Update-Branding } catch { Write-Log "이름 바꾸기 실패: $_" }
  Repair-Shortcuts $magma
  $magmaArgs = @("--remote-debugging-port=$Port", '--remote-debugging-address=127.0.0.1')
  if (-not (Test-Port)) {
    if (Test-MagmaRunning) {
      if (-not (Ask-YesNo "Magma가 이미 켜져 있어요.`nMagma Extension을 쓰려면 Magma를 한 번 다시 열어야 해요. 지금 다시 열까요?")) {
        exit 0
      }
      Stop-Magma
    }
    Write-Log "Magma 열기: $magma"
    Start-Process -FilePath $magma -ArgumentList $magmaArgs
    $StartedAt = Get-Date
    for ($i = 0; $i -lt 60 -and -not (Test-Port); $i++) { Start-Sleep -Milliseconds 500 }
    if (-not (Test-Port)) { Write-Log 'Magma 원격 연결 실패'; Show-Info 'Magma에 연결하지 못했어요. Magma가 업데이트로 막았을 수 있어요.'; exit 1 }
  }

  Load-Wand
  try { $AdSrc = Load-Adblock } catch { $AdSrc = $null }
  $lastUpdate = Get-Date
  $misses = 0
  while ($true) {
    $targets = Get-Targets
    if ($null -eq $targets) {
      if (-not (Test-MagmaRunning)) { $misses++ } else { $misses = 0 }
      if ($misses -ge 4) {
        # Magma 앱 업데이트는 앱을 껐다가 '스스로' 다시 켠다(실행기를 거치지 않아 원격 연결 포트가 없음).
        # 2분 동안 지켜보다가 다시 켜지면: 업데이트가 덮어쓴 바로가기를 고치고, 다시 열어 Magma Extension을 켤지 묻는다.
        Write-Log 'Magma 종료 → 다시 켜지는지 2분 지켜봄'
        $back = $false
        for ($w = 0; $w -lt 120 -and -not $back; $w++) { Start-Sleep -Seconds 1; $back = Test-MagmaRunning }
        if (-not $back) { Write-Log 'Magma 종료 → 실행기 종료'; break }
        Start-Sleep -Seconds 4
        Close-Persist; $StartedAt = Get-Date; $Reloaded = @{}   # 새 화면: 광고 숨기기 등록·첫 새로고침을 다시
        if (Test-Port) { $misses = 0; continue }   # 포트가 있으면(실행기를 거쳐 켜짐) 그대로 이어서
        Write-Log 'Magma가 실행기 없이 다시 켜짐'
        $magma = Find-Magma
        try { Repair-Shortcuts $magma } catch { Write-Log "바로가기 고치기 실패: $_" }
        # 방금 켜졌으면(아직 그리기 전) 묻지 않고 다시 연다. 한참 지났으면 물어본다
        if (-not (Get-FreshBareMagma)) {
          if (-not (Ask-YesNo "Magma가 Magma Extension 없이 다시 켜졌어요.`nMagma Extension을 쓰려면 Magma를 한 번 다시 열어야 해요. 지금 다시 열까요?")) { break }
        }
        Stop-Magma
        Write-Log "Magma 다시 열기: $magma"
        Start-Process -FilePath $magma -ArgumentList $magmaArgs
        $StartedAt = Get-Date
        for ($i = 0; $i -lt 60 -and -not (Test-Port); $i++) { Start-Sleep -Milliseconds 500 }
        if (-not (Test-Port)) { Write-Log 'Magma 원격 연결 실패'; break }
        $misses = 0; Load-Wand; continue
      }
    } else {
      $misses = 0
      foreach ($t in $targets) {
        if ($t.type -eq 'page' -and $t.url -match '^https://([a-z0-9-]+\.)?magma\.com/' -and $t.webSocketDebuggerUrl) {
          try { Drain-Persist; Ensure-StartScript $t } catch { Write-Log "광고 숨기기 실패: $_" }
          try { Sync-Target $t } catch { Write-Log "넣기 실패: $_" }
        }
      }
    }
    # 1분마다 새 버전 확인(작은 version.json만, 새 버전일 때만 내려받음) → 받으면 다음 바퀴에서 열린 화면에 바로 바꿔 끼움
    if (((Get-Date) - $lastUpdate).TotalMinutes -ge [double]$Cfg.checkMinutes) {
      $lastUpdate = Get-Date
      try { Update-Files | Out-Null; Load-Wand; $AdSrc = Load-Adblock; Sync-ChromeExtension } catch { Write-Log "업데이트 확인 실패: $_" }
      try { Repair-RunKey $magma } catch { Write-Log "자동 실행 고치기 실패: $_" }   # Magma가 켜질 때 자동 실행 값을 다시 쓸 수 있음
    }
    Start-Sleep -Milliseconds 1500
  }
} finally {
  Close-Persist
  $mutex.ReleaseMutex(); $mutex.Dispose()
}
# Magma를 끈 뒤에도 조용히 지켜본다: 작업 표시줄 등으로 실행기 없이 다시 켜면 바로 Magma Extension과 함께 다시 연다
try { Watch-Magma } catch { Write-Log "지켜보기 멈춤: $_" }
