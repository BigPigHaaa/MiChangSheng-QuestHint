<#
.SYNOPSIS
    打包《全支线任务提示》为可直接解压到游戏根目录的 zip。

.DESCRIPTION
    从 Config\modConfig.json 读取 Mod 名称与版本，生成：
        dist\<名称>_v<版本>.zip
    zip 内结构（正斜杠，符合 zip 规范）：
        plugins/Next/mod<名称>/Config|Data|Lua|NData/...
        logo.png
    解压到游戏根目录即可生效。

.PARAMETER OutputDir
    输出目录，默认是脚本同级的 dist\。

.EXAMPLE
    .\build.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputDir = (Join-Path $PSScriptRoot 'dist')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root    = $PSScriptRoot
$cfgPath = Join-Path $root 'Config\modConfig.json'

if (-not (Test-Path $cfgPath)) { throw "找不到清单文件: $cfgPath" }

$cfg     = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
$name    = $cfg.Name
$version = $cfg.Version
$author  = $cfg.Author

Write-Host ""
Write-Host "== 打包 $name v$version ==" -ForegroundColor Cyan
Write-Host "   作者: $author"

# ---------- 1. 作者字段残留检查 ----------
$stale = Get-ChildItem $root -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '\\\.git\\|\\dist\\' -and $_.Extension -in '.lua', '.json', '.md' } |
    Select-String -Pattern 'WorkBuddy' -ErrorAction SilentlyContinue

if ($stale) {
    Write-Host "   警告: 仍有 WorkBuddy 残留 ——" -ForegroundColor Yellow
    $stale | ForEach-Object { Write-Host "     $($_.Path):$($_.LineNumber)" -ForegroundColor Yellow }
} else {
    Write-Host "   作者字段检查: 无残留" -ForegroundColor DarkGray
}

# ---------- 2. 暂存到临时目录 ----------
$stage  = Join-Path ([System.IO.Path]::GetTempPath()) ("questhint_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$modDir = Join-Path $stage "plugins\Next\mod$name"
New-Item -ItemType Directory -Path $modDir -Force | Out-Null

foreach ($d in 'Config', 'Data', 'Lua', 'NData') {
    $srcDir = Join-Path $root $d
    if (Test-Path $srcDir) {
        Copy-Item $srcDir -Destination $modDir -Recurse -Force
    } else {
        Write-Host "   跳过（目录不存在）: $d" -ForegroundColor Yellow
    }
}

$logo = Join-Path $root 'assets\logo.png'
if (Test-Path $logo) { Copy-Item $logo -Destination (Join-Path $stage 'logo.png') -Force }

# ---------- 3. 压缩（手动写条目，路径统一用正斜杠）----------
if (-not (Test-Path $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir | Out-Null }

$zip = Join-Path $OutputDir ("{0}_v{1}.zip" -f $name, $version)
if (Test-Path $zip) { Remove-Item $zip -Force }

$fs = [System.IO.File]::Open($zip, [System.IO.FileMode]::Create)
$arch = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    Get-ChildItem $stage -Recurse -File | ForEach-Object {
        $rel   = ($_.FullName.Substring($stage.Length + 1)) -replace '\\', '/'
        $entry = $arch.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
        $entry.LastWriteTime = $_.LastWriteTime
        $es  = $entry.Open()
        $src = [System.IO.File]::OpenRead($_.FullName)
        try { $src.CopyTo($es) } finally { $src.Dispose(); $es.Dispose() }
    }
} finally {
    $arch.Dispose()
    $fs.Dispose()
}

# ---------- 4. 校验并清理 ----------
$archive = [System.IO.Compression.ZipFile]::OpenRead($zip)
$entries = @($archive.Entries | Where-Object { $_.Length -gt 0 })
$badPath = @($entries | Where-Object { $_.FullName -match '\\' })
$archive.Dispose()

Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue

$size = (Get-Item $zip).Length

Write-Host ""
Write-Host "   输出: $zip" -ForegroundColor Green
Write-Host ("   体积: {0:N1} KB | 文件数: {1}" -f ($size / 1KB), $entries.Count)
if ($badPath) {
    Write-Host ("   警告: {0} 个条目仍含反斜杠" -f $badPath.Count) -ForegroundColor Yellow
} else {
    Write-Host "   路径检查: 全部使用正斜杠" -ForegroundColor DarkGray
}
Write-Host "   用法: 解压到游戏根目录，覆盖 plugins 目录" -ForegroundColor DarkGray
Write-Host ""
