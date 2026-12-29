# 袁宇宙AI · Windows 终端安装
# 用法（任选其一）：
#   irm https://raw.githubusercontent.com/Panghooo/YuanoAI/main/install.ps1 | iex
#   pwsh -File install.ps1 -Dir "D:\Apps"
# 做的事：取最新版包 → 核对大小与 SHA256 → 解压 → 交给包内的 runtime\elevate-install.ps1 落盘（备份、停助手、按清单清残留、装面板）
# 说明：包放在任何可写位置都行，不要放到 Photoshop 的 Plug-ins 目录里。
[CmdletBinding()]
param(
  [string]$Dir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) '袁宇宙AI-Win'),
  [string]$Proxy = $env:YJ_PROXY
)

$ErrorActionPreference = 'Stop'

$RAW = 'https://raw.githubusercontent.com/Panghooo/YuanoAI/main'
$CDN = 'https://cdn.jsdelivr.net/gh/Panghooo/YuanoAI@main'
$CURL = Join-Path $env:SystemRoot 'System32\curl.exe'
if (-not (Test-Path $CURL)) { $CURL = (Get-Command curl.exe -ErrorAction SilentlyContinue).Source }

function Say($text) { Write-Host "[袁宇宙AI] $text" }
function Fail($text) { throw $text }

# 取一个仓库里的文件：先直连 raw，再直连 jsDelivr，给了代理才补一轮走代理的。
# 用系统自带 curl，避开 Invoke-WebRequest 吞掉系统代理设置的行为（国内最常见的失败原因）。
function Fetch-Remote([string]$path, [string]$dest) {
  $targets = @("$RAW/$path", "$CDN/$path")
  $attempts = @()
  foreach ($u in $targets) { $attempts += @{ url = $u; proxy = $null } }
  if ($Proxy) { foreach ($u in $targets) { $attempts += @{ url = $u; proxy = $Proxy } } }
  $last = ''
  foreach ($a in $attempts) {
    if ($CURL) {
      $cargs = @('-fsSL', '--retry', '2', '--max-time', '900', '-A', 'yuanuzhou-installer', '-o', $dest)
      if ($a.proxy) { $cargs += @('-x', $a.proxy) }
      $cargs += $a.url
      & $CURL @cargs 2>$null | Out-Null
      $code = $LASTEXITCODE
      if ($code -eq 0 -and (Test-Path $dest) -and (Get-Item $dest).Length -gt 0) { return }
      $last = "curl 退出码 $code"
    } else {
      try {
        if ($a.proxy) { Invoke-WebRequest -UseBasicParsing -Uri $a.url -OutFile $dest -TimeoutSec 900 -Proxy $a.proxy }
        else { Invoke-WebRequest -UseBasicParsing -Uri $a.url -OutFile $dest -TimeoutSec 900 }
        if ((Test-Path $dest) -and (Get-Item $dest).Length -gt 0) { return }
      } catch { $last = $_.Exception.Message }
    }
  }
  Fail "取不到 $path（$last）。国内网络常需要代理，可加参数重试：-Proxy http://127.0.0.1:7899"
}

function Get-RemoteText([string]$path) {
  $dest = Join-Path $tmp ('remote-' + [Guid]::NewGuid().ToString('N').Substring(0, 6) + '.txt')
  Fetch-Remote $path $dest
  return [IO.File]::ReadAllText($dest)
}

# 2.2.22：先找插件自己装好的那份 node（%LOCALAPPDATA%\YuanoAI\node），再退到系统 node，
# 最后才 winget 装 —— 与安装包内的 node 位置保持一致，不重复占一份。
function Find-Node {
  $local = Join-Path $env:LOCALAPPDATA 'YuanoAI\node\node.exe'
  if (Test-Path $local) { return $local }
  $cmd = Get-Command node -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  foreach ($p in @("$env:ProgramFiles\nodejs\node.exe", "${env:ProgramFiles(x86)}\nodejs\node.exe")) {
    if (Test-Path $p) { return $p }
  }
  return $null
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('yj-install-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
  Say '读取更新清单…'
  $manifest = Get-RemoteText 'update.json' | ConvertFrom-Json
  if ($manifest.builds -and $manifest.builds.win) { $build = $manifest.builds.win }
  elseif (-not $manifest.builds -and "$($manifest.platform)" -in @('win', '')) { $build = $manifest }
  else { Fail '更新清单里没有 Windows 包' }

  $ver = "$($build.version)"
  $wantSize = [int64]$build.size
  $wantSha = "$($build.sha256)".ToLower()
  Say "目标版本 $ver"

  $zip = Join-Path $tmp "yuanyuzhou-ai-$ver-win.zip"
  Fetch-Remote "dist/yuanyuzhou-ai-$ver-win.zip" $zip
  $size = (Get-Item $zip).Length
  if ($wantSize -and $size -ne $wantSize) { Fail "包大小不对：期望 $wantSize 字节，实际 $size 字节，已中止" }
  if ($wantSha) {
    $sha = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    if ($sha -ne $wantSha) { Fail "SHA256 校验不通过（期望 $($wantSha.Substring(0,12))…，实际 $($sha.Substring(0,12))…），已中止" }
  }
  Say '包校验通过'

  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $ex = Join-Path $tmp 'ex'
  New-Item -ItemType Directory -Force -Path $ex | Out-Null
  [IO.Compression.ZipFile]::ExtractToDirectory($zip, $ex, [Text.Encoding]::UTF8)
  $root = Get-ChildItem $ex -Directory | Select-Object -First 1
  if (-not $root) { Fail '包结构不对：解压后没找到插件文件夹' }

  $node = Find-Node
  $major = 0
  if ($node) {
    try { $major = [int](& $node -e 'process.stdout.write(process.versions.node.split(".")[0])') } catch { $major = 0 }
  }
  if (-not $node -or $major -lt 22) {
    if (Get-Command winget -ErrorAction SilentlyContinue) {
      Say '未检测到 Node.js 22，正在用 winget 静默安装（通常 10–60 秒，最长等 2 分钟）…'
      try {
        $p0 = Start-Process winget -ArgumentList 'install','--id','OpenJS.NodeJS.LTS','-e','--silent','--accept-package-agreements','--accept-source-agreements' -PassThru -WindowStyle Hidden
        if (-not $p0.WaitForExit(120000)) { Say 'winget 超时，继续检查是否已装好…' }
      } catch { }
      $node = Find-Node
      $major = 0
      if ($node) { try { $major = [int](& $node -e 'process.stdout.write(process.versions.node.split(".")[0])') } catch { $major = 0 } }
    }
  }
  if (-not $node -or $major -lt 22) {
    Fail '需要 Node.js 22 或更新版本（含 npm）：https://nodejs.org/zh-cn/download ，装好后重跑这条命令'
  }
  Say "Node.js $(& $node -v)"

  # 2.2.22：不再自己往安装目录里拷文件 —— 交给包里的安装器，它才有备份、
  # 「正在出图就等这一单画完」、按清单清残留、失败回滚这一整套。
  $elev = Join-Path $root.FullName 'runtime\elevate-install.ps1'
  if (-not (Test-Path $elev)) { Fail '包结构不对：里面没有 runtime\elevate-install.ps1（请重新下载最新包）' }
  $doc = [Environment]::GetFolderPath('MyDocuments')
  Say '面板要装进 Photoshop 的 Plug-ins（在 Program Files 下），接下来会弹一次管理员确认…'
  $argStr = '-NoProfile -ExecutionPolicy Bypass -File "' + $elev + '" -Src "' + $root.FullName + '" -Target "' + $Dir + '" -Node "' + $node + '" -Documents "' + $doc + '"'
  $proc = Start-Process powershell.exe -ArgumentList $argStr -Verb RunAs -Wait -PassThru
  $code = $proc.ExitCode
  $logPath = Join-Path $doc 'SmartEdit-Work\安装-提权.log'
  if ($code -eq 3) { Fail '已取消管理员授权：一个文件都没改，旧版继续可用' }
  if ($code -eq 4) { Fail '后台还在出图或助手停不下来，这次没动文件；等这一单画完，重跑这条命令即可' }
  if ($code -eq 5) { Fail "复制失败，旧版已还原；详见 $logPath" }
  if ($code -eq 6) { Fail "面板没装进 Photoshop 的 Plug-ins，旧版已还原；详见 $logPath" }
  if ($code -eq 7) { Fail "安装失败且旧版还原没做成；旧版备份保留着，位置写在 $(Join-Path $doc 'SmartEdit-Work\rollback-pending.json')" }
  if ($code -ne 0) { Fail "安装器返回 $code，详见 $logPath" }
  Say "已装到 $Dir"

  # 安装器只落盘，不起后台进程 —— 这一步和「双击启动助手.cmd」等价。
  Say '拉起后台助手…'
  $null = & schtasks.exe /run /tn 'YuanoAI Assistant' 2>&1
  if ($LASTEXITCODE -ne 0) {
    $starter = Join-Path $Dir '启动助手.cmd'
    if (Test-Path $starter) {
      Start-Process cmd.exe -ArgumentList '/c', ('"' + $starter + '"') -WorkingDirectory $Dir -Wait
    }
  }

  Say '安装完成'
  Say '打开 Photoshop → 插件 → 袁宇宙 AI；首次打开会自动建好工作目录（文档 / SmartEdit-Work）'
  Say '在「设置」里扫码登录即梦、连接 ChatGPT，就能开始出图'
}
finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
