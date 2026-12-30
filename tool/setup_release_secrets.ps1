# 从本机 android/key.properties 读取签名信息，一键上传为 GitHub Actions Secrets，
# 供 .github/workflows/release.yml 自动签名并发布 Android APK。
#
# 全程通过标准输入把密钥交给 gh secret set，不在终端打印任何密码或私钥内容。
#
# 用法: .\tool\setup_release_secrets.ps1
# 可选: .\tool\setup_release_secrets.ps1 -Repo owner/repo

param(
  [string]$Repo = ''
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
  throw '未找到 GitHub CLI (gh)，请先安装并执行 gh auth login。'
}

$root = Split-Path -Parent $PSScriptRoot
$propsPath = Join-Path $root 'android\key.properties'
if (-not (Test-Path $propsPath)) {
  throw "找不到 $propsPath，请先参考 android/key.properties.example 准备本机签名配置。"
}

function Unescape-JavaPropertyValue([string]$raw) {
  $sb = New-Object System.Text.StringBuilder
  $i = 0
  while ($i -lt $raw.Length) {
    if ($raw[$i] -eq '\' -and ($i + 1) -lt $raw.Length) {
      $next = $raw[$i + 1]
      switch ($next) {
        '\' { [void]$sb.Append('\') }
        'n' { [void]$sb.Append("`n") }
        'r' { [void]$sb.Append("`r") }
        't' { [void]$sb.Append("`t") }
        default { [void]$sb.Append($next) }
      }
      $i += 2
    } else {
      [void]$sb.Append($raw[$i])
      $i += 1
    }
  }
  return $sb.ToString()
}

$props = @{}
foreach ($line in Get-Content $propsPath -Encoding UTF8) {
  $trimmed = $line.Trim()
  if (-not $trimmed -or $trimmed.StartsWith('#') -or $trimmed.StartsWith('!')) {
    continue
  }
  $idx = $trimmed.IndexOf('=')
  if ($idx -lt 1) { continue }
  $k = $trimmed.Substring(0, $idx).Trim()
  $v = Unescape-JavaPropertyValue ($trimmed.Substring($idx + 1).TrimStart())
  $props[$k] = $v
}

foreach ($required in @('storeFile', 'storePassword', 'keyAlias', 'keyPassword')) {
  if (-not $props.ContainsKey($required) -or [string]::IsNullOrEmpty($props[$required])) {
    throw "android/key.properties 缺少字段：$required"
  }
}

$storeFile = $props['storeFile']
if (-not [IO.Path]::IsPathRooted($storeFile)) {
  $appRelative = Join-Path (Join-Path $root 'android\app') $storeFile
  $androidRelative = Join-Path (Join-Path $root 'android') $storeFile
  if (Test-Path $appRelative) {
    $storeFile = $appRelative
  } elseif (Test-Path $androidRelative) {
    $storeFile = $androidRelative
  }
}

if (-not (Test-Path $storeFile)) {
  throw "找不到 keystore 文件：$storeFile"
}

$keystoreBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($storeFile))

function Set-GhSecret([string]$name, [string]$value) {
  $ghExe = (Get-Command gh).Source
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $ghExe
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardError = $true
  $psi.UseShellExecute = $false
  $argList = @('secret', 'set', $name)
  if ($Repo) {
    $argList += @('--repo', $Repo)
  }
  $psi.Arguments = ($argList | ForEach-Object {
    if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
  }) -join ' '

  $proc = [System.Diagnostics.Process]::Start($psi)
  try {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($value)
    $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $proc.StandardInput.Close()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) {
      throw "上传 Secret $name 失败（退出码 $($proc.ExitCode)）：$stderr"
    }
  } finally {
    $proc.Dispose()
  }
  Write-Host "已配置 Secret: $name"
}

Set-GhSecret 'ANDROID_KEYSTORE_BASE64' $keystoreBase64
Set-GhSecret 'ANDROID_KEYSTORE_PASSWORD' $props['storePassword']
Set-GhSecret 'ANDROID_KEY_ALIAS' $props['keyAlias']
Set-GhSecret 'ANDROID_KEY_PASSWORD' $props['keyPassword']

Write-Host ''
Write-Host '全部 4 个 Android 签名 Secrets 配置完成。之后推送 v* tag 即可自动构建并发布 Release。'
