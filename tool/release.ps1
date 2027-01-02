# 升级 pubspec.yaml 版本号、提交并创建 v* tag，配合 .github/workflows/release.yml 自动发版。
#
# 构建号沿用 YYYYMMDDNN 规则；同一天内重复发版自动 +1，确保 Android versionCode 严格递增。
#
# 用法:
#   .\tool\release.ps1 1.3.0          # 仅在本地提交并打 tag
#   .\tool\release.ps1 1.3.0 -Push    # 提交、打 tag 并推送到 origin 触发自动发版

param(
  [Parameter(Mandatory = $true, Position = 0)]
  [string]$Version,
  [switch]$Push
)

$ErrorActionPreference = 'Stop'

$Version = $Version.Trim()
if ($Version.StartsWith('v')) {
  $Version = $Version.Substring(1)
}
if ($Version -notmatch '^\d+\.\d+\.\d+([-.][0-9A-Za-z.]+)?$') {
  throw "版本号格式无效：$Version（期望类似 1.3.0 或 1.3.0-beta.1）"
}

$tag = "v$Version"
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  $status = git status --porcelain
  if ($status) {
    throw "工作区有未提交的改动，请先提交或暂存后再发版。`n$status"
  }

  git rev-parse -q --verify "refs/tags/$tag" | Out-Null
  if ($LASTEXITCODE -eq 0) {
    throw "本地已存在 tag $tag。"
  }

  $pubspecPath = Join-Path $root 'pubspec.yaml'
  $content = [IO.File]::ReadAllText($pubspecPath, [Text.UTF8Encoding]::new($false))
  $match = [regex]::Match($content, '(?m)^version:\s*([^+\r\n]+)\+(\d+)[ \t]*\r?$')
  if (-not $match.Success) {
    throw '无法在 pubspec.yaml 中解析 version: X.Y.Z+BUILD 行。'
  }

  $currentBuild = [int64]$match.Groups[2].Value
  $todayBase = [int64]((Get-Date).ToString('yyyyMMdd') + '01')
  $nextBuild = if ($currentBuild -ge $todayBase) { $currentBuild + 1 } else { $todayBase }

  $newVersionLine = "version: $Version+$nextBuild"
  $replaceRegex = [regex]::new('(?m)^version:\s*[^\r\n]+(?=\r?$)')
  $updated = $replaceRegex.Replace($content, $newVersionLine, 1)
  if ($updated -eq $content) {
    throw '未能更新 pubspec.yaml 中的 version 行。'
  }
  [IO.File]::WriteAllText($pubspecPath, $updated, [Text.UTF8Encoding]::new($false))

  $appVersionPath = Join-Path $root 'lib/utils/app_version.dart'
  if (Test-Path $appVersionPath) {
    $verContent = [IO.File]::ReadAllText($appVersionPath, [Text.UTF8Encoding]::new($false))
    $verUpdated = [regex]::Replace($verContent, "const String kAppVersion = '[^']+';", "const String kAppVersion = '$Version';")
    $verUpdated = [regex]::Replace($verUpdated, "const String kAppBuildNumber = '[^']+';", "const String kAppBuildNumber = '$nextBuild';")
    [IO.File]::WriteAllText($appVersionPath, $verUpdated, [Text.UTF8Encoding]::new($false))
  }

  git add pubspec.yaml lib/utils/app_version.dart
  if ($LASTEXITCODE -ne 0) { throw 'git add 失败。' }
  git commit -m "release: $tag"
  if ($LASTEXITCODE -ne 0) { throw 'git commit 失败。' }

  git tag -a $tag -m "Release $tag"
  if ($LASTEXITCODE -ne 0) { throw 'git tag 失败。' }

  Write-Host "已生成版本提交与标签：$tag ($newVersionLine)"

  if ($Push) {
    git push origin HEAD $tag
    if ($LASTEXITCODE -ne 0) { throw 'git push 失败。' }
    Write-Host "已推送到 origin，GitHub Actions Release 流水线已触发。"
  } else {
    Write-Host ''
    Write-Host "确认无误后执行以下命令触发自动发版："
    Write-Host "  git push origin HEAD $tag"
  }
} finally {
  Pop-Location
}
