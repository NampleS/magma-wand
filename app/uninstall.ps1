# Magma Extension 제거 (Magma 앱은 그대로 둔다)
# - 앱 목록(설정 > 앱)에서 지울 때, 그리고 MagmaExtension-Remove.cmd(폴더가 이미 지워진 뒤에도 됨)로 쓴다
# - -AppOnly: Magma 앱만 지웠을 때(웹에서만 쓰는 사람) 실행기·설치 도구가 부른다.
#   앱 바로가기·자동 실행 연결만 정리하고, 웹(크롬) 확장 폴더와 자동 업데이트는 그대로 둔다.
# 백업 기록에만 기대지 않고, 이 컴퓨터에서 run.vbs를 부르는 곳(바로가기·시작 프로그램·자동 실행)을 모두 찾아 원래대로 돌린다.
param(
  [switch]$Quiet,         # 질문·안내 없이 (자동 정리)
  [switch]$AppOnly,       # 앱 연결만 정리 (확장은 남김)
  [string]$Root = ''
)
$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
if (-not $Root) { $Root = if ($env:MAGMAWAND_ROOT) { $env:MAGMAWAND_ROOT } else { Join-Path $env:LOCALAPPDATA 'MagmaWand' } }
$Root = $Root.TrimEnd('\')
function Say($t, $c = 'Gray') { if (-not $Quiet) { Write-Host $t -ForegroundColor $c } }

# 'MagmaWand 폴더의 run.vbs'를 가리키는지 (예전 설치 위치 포함)
function Test-OurVbs([string]$s) { return ($s -and $s -match 'run\.vbs' -and $s -match 'MagmaWand') }

# Magma 앱 위치 (지웠으면 $null)
function Find-MagmaExe {
  $cands = @()
  try { $c = Get-Content (Join-Path $Root 'config.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json; if ($c.magma) { $cands += $c.magma } } catch { }
  $cands += (Join-Path $env:LOCALAPPDATA 'Programs\magma-app\Magma.exe')
  foreach ($hive in @('HKCU:', 'HKLM:')) {
    foreach ($k in Get-ChildItem "$hive\Software\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue) {
      $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
      if ($p.DisplayName -like 'Magma*' -and $p.DisplayName -ne 'Magma Extension' -and $p.InstallLocation) { $cands += (Join-Path $p.InstallLocation 'Magma.exe') }
    }
  }
  foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
  return $null
}
$magma = Find-MagmaExe
$Test = [bool]$env:MAGMAWAND_SHORTCUT_DIRS   # 시험용: 정해 준 폴더·시험용 자동 실행 키만 다루고, 실제 실행기·앱 목록은 건드리지 않음
if ($env:MAGMAWAND_TEST_NOMAGMA) { $magma = $null }

# 1) 실행기·지켜보기 멈추기
if (-not $Test -and -not $AppOnly) { Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='wscript.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -match 'MagmaWand' -and $_.CommandLine -match 'boot\.ps1|launcher\.ps1|run\.vbs' -and $_.ProcessId -ne $PID } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } }

# 2) 바로가기: run.vbs를 부르는 것을 모두 찾아서 Magma로 되돌리거나(앱이 있으면) 지운다
$shell = New-Object -ComObject WScript.Shell
$backup = @{}
try { $b = Get-Content (Join-Path $Root 'shortcuts-backup.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json; foreach ($pr in $b.PSObject.Properties) { $backup[$pr.Name] = $pr.Value } } catch { }
$dirs = @(
  [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'),
  [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Startup'),
  (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch')
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
if ($Test) { $dirs = $env:MAGMAWAND_SHORTCUT_DIRS -split ';' | Where-Object { Test-Path $_ } }
$fixed = 0
foreach ($dir in $dirs) {
  foreach ($lnk in Get-ChildItem -Path $dir -Filter '*.lnk' -Recurse -Depth 4 -ErrorAction SilentlyContinue) {
    try {
      $s = $shell.CreateShortcut($lnk.FullName)
      if (-not (Test-OurVbs ($s.Arguments + ' ' + $s.TargetPath))) { continue }
      $isUpdater = $lnk.Name -match '업데이트 확인' -or $s.Arguments -match '/repair'
      if ($AppOnly -and $isUpdater) { continue }   # 웹 확장 자동 업데이트용이라 남김
      $isOwn = $isUpdater -or $lnk.Name -match '마법봉|\(Extension\)'
      $bk = $backup[$lnk.FullName]
      if (-not $isOwn -and $bk -and $bk.target -and (Test-Path $bk.target)) {
        $s.TargetPath = $bk.target; $s.Arguments = $bk.args; $s.IconLocation = $bk.icon; $s.WorkingDirectory = $bk.dir; $s.Save()
      } elseif (-not $isOwn -and $magma) {
        $s.TargetPath = $magma; $s.Arguments = ''; $s.IconLocation = "$magma,0"; $s.WorkingDirectory = (Split-Path $magma -Parent); $s.Save()
      } else {
        Remove-Item -LiteralPath $lnk.FullName -Force -ErrorAction SilentlyContinue
      }
      $fixed++
    } catch { }
  }
}

# 3) 자동 실행(시작 프로그램): run.vbs를 부르는 값은 원래 Magma 값으로, Magma가 없으면 지운다
$rk = if ($Test) { $env:MAGMAWAND_RUNKEY } else { 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
$runBackup = @{}
try { $b = Get-Content (Join-Path $Root 'run-backup.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json; foreach ($pr in $b.PSObject.Properties) { $runBackup[$pr.Name] = [string]$pr.Value } } catch { }
$props = Get-ItemProperty $rk -ErrorAction SilentlyContinue
if ($props) {
  foreach ($pr in $props.PSObject.Properties) {
    if ($pr.Name -like 'PS*' -or -not ($pr.Value -is [string]) -or -not (Test-OurVbs $pr.Value)) { continue }
    if ($magma -and $runBackup[$pr.Name]) { Set-ItemProperty -Path $rk -Name $pr.Name -Value $runBackup[$pr.Name] }
    elseif ($magma) { Set-ItemProperty -Path $rk -Name $pr.Name -Value ('"' + $magma + '"') }
    else { Remove-ItemProperty -Path $rk -Name $pr.Name -ErrorAction SilentlyContinue }
    $fixed++
  }
}
if ($AppOnly) { return }
# 시작 프로그램 '꺼짐' 기록에 남은 것도 정리 (작업 관리자 > 시작 앱 목록)
$sa = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'
if (-not $Test) { foreach ($n in @('Magma Extension (업데이트 확인).lnk', 'Magma 마법봉 (업데이트 확인).lnk')) { Remove-ItemProperty -Path $sa -Name $n -ErrorAction SilentlyContinue } }

# 4) 앱 목록에서 빼기
if (-not $Test) { Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\MagmaWand' -Recurse -Force -ErrorAction SilentlyContinue }

Say ''
Say 'Magma Extension을 지웠어요. Magma 앱은 그대로예요.' 'Green'
Say "정리한 곳: $fixed 군데"
Say 'Magma가 켜져 있다면 한 번 다시 열면 Magma Extension이 사라져요.'
Say '크롬 확장을 설치했었다면 chrome://extensions 에서 Magma Extension을 직접 지워 주세요.'
Say ''
if (-not $Quiet) { Read-Host '엔터를 누르면 창이 닫혀요' | Out-Null }

# 5) 폴더 지우기 (이 스크립트가 끝난 뒤). 이름이 MagmaWand인 폴더만 지운다(엉뚱한 폴더를 지우지 않게)
if ((Split-Path $Root -Leaf) -eq 'MagmaWand' -and (Test-Path -LiteralPath $Root)) {
  Start-Process cmd.exe -ArgumentList '/c', "timeout /t 2 >nul & rmdir /s /q `"$Root`"" -WindowStyle Hidden
}
