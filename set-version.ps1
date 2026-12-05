<#
.SYNOPSIS
    一处修改，同步《全支线任务提示》的版本号。

.DESCRIPTION
    版本号散落在三处（README 里有两处，同一文件）：
        1. Config\modConfig.json     "Version"（清单权威值，build.ps1 读它）
        2. Lua\questlogic.lua        local MOD_VERSION（运行时自报版本，日志会打印）
        3. README.md                 当前版本行 + 打包示例文件名

    刻意不动的地方（属于历史记录，改了就是篡改事实）：
        · README 里「1.11 起不再挂 TimeChange」这类说明
        · README 更新日志里的「### 1.11」条目 —— 升版本后请手动新增一条

.PARAMETER Version
    目标版本号，形如 1.12 / 1.12.1。

.PARAMETER DryRun
    只显示将要改什么，不写文件。

.EXAMPLE
    .\set-version.ps1 1.12
.EXAMPLE
    .\set-version.ps1 -Version 1.12 -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Version,

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

if ($Version -notmatch '^\d+(\.\d+){1,3}$') {
    throw "版本号格式不对：「$Version」。应为 1.12 或 1.12.1 这种形式。"
}

$root = $PSScriptRoot

# ---------- 目标：按文件分组，同一文件的多条规则在一次写入里完成 ----------
# 每条规则的捕获组必须是 3 个：前缀 / 版本 / 后缀
$plan = @(
    @{
        File  = 'Config\modConfig.json'
        Rules = @(
            @{ Label = 'modConfig.json Version'; Pattern = '("Version"\s*:\s*")([0-9.]+)(")' }
        )
    },
    @{
        File  = 'Lua\questlogic.lua'
        Rules = @(
            @{ Label = 'questlogic.lua MOD_VERSION'; Pattern = "(local MOD_VERSION\s*=\s*')([0-9.]+)(')" }
        )
    },
    @{
        File  = 'README.md'
        Rules = @(
            @{ Label = 'README 当前版本行';      Pattern = '(当前版本：\*\*)([0-9.]+)(\*\*)' }
            @{ Label = 'README 打包示例文件名';  Pattern = '(dist\\全支线任务提示_v)([0-9.]+)(\.zip)' }
        )
    }
)

Write-Host ""
Write-Host "== 设置版本号 → $Version ==" -ForegroundColor Cyan
if ($DryRun) { Write-Host "   （DryRun：不会写入任何文件）" -ForegroundColor Yellow }
Write-Host ""

# 按原样读取，记住 BOM 状态，写回时保持一致
function Read-KeepBom([string]$path) {
    $bytes  = [System.IO.File]::ReadAllBytes($path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $text   = [System.Text.Encoding]::UTF8.GetString($bytes)
    if ($hasBom) { $text = $text.TrimStart([char]0xFEFF) }
    return [pscustomobject]@{ Text = $text; HasBom = $hasBom }
}

# ---------- 第一遍：逐个文件读一次，逐条规则检查匹配 ----------
$jobs = @()
foreach ($entry in $plan) {
    $path = Join-Path $root $entry.File
    if (-not (Test-Path $path)) { throw "找不到文件: $($entry.File)" }

    $file = Read-KeepBom $path
    $text = $file.Text
    $results = @()

    foreach ($rule in $entry.Rules) {
        $m = [regex]::Match($text, $rule.Pattern)
        if (-not $m.Success) {
            throw "在 $($entry.File) 里没匹配到版本号（规则: $($rule.Label)）。请确认文件没被改动过。"
        }
        $results += [pscustomobject]@{
            Label = $rule.Label
            Pattern = $rule.Pattern
            Old = $m.Groups[2].Value
        }
        # 在累积文本上就地替换，保证多规则互不覆盖
        $replacement = '${1}' + $Version + '${3}'
        $text = [regex]::Replace($text, $rule.Pattern, $replacement, 'None')
    }

    $jobs += [pscustomobject]@{
        Path   = $path
        File   = $entry.File
        Old    = $file.Text
        New    = $text
        HasBom = $file.HasBom
        Rules  = $results
    }
}

# ---------- 第二遍：每文件只写一次 ----------
$oldValues = @()
foreach ($job in $jobs) {
    $changed = $job.Old -ne $job.New
    foreach ($r in $job.Rules) {
        $oldValues += $r.Old
        $isChanged = $r.Old -ne $Version
        $mark = if ($isChanged) { '改动' } else { '已经是' }
        $show = if ($isChanged) { "$($r.Old) → $Version" } else { $Version }
        Write-Host ("   [{0}] {1,-30} {2,-13} {3}" -f $mark, $r.Label, $show, $job.File)
    }
    if ($changed -and -not $DryRun) {
        [System.IO.File]::WriteAllText($job.Path, $job.New, (New-Object System.Text.UTF8Encoding($job.HasBom)))
    }
}

Write-Host ""
if ($DryRun) {
    Write-Host "   DryRun 结束，未写入。" -ForegroundColor Yellow
} else {
    Write-Host "   全部写入完成。建议接着：" -ForegroundColor Green
    Write-Host "     .\build.ps1     # 重新打包（版本号从 modConfig.json 读）" -ForegroundColor DarkGray
    Write-Host "     git diff        # 确认改动" -ForegroundColor DarkGray
    Write-Host "     别忘了手动在 README 更新日志里补一条 ### $Version" -ForegroundColor Yellow
}

# ---------- 残留检查（DryRun 跳过；排除已改文件与脚本自身）----------
if (-not $DryRun) {
    $targetPaths = @($jobs | ForEach-Object { $_.Path })
    $selfPath    = $PSCommandPath
    foreach ($old in ($oldValues | Sort-Object -Unique)) {
        if ($old -eq $Version) { continue }
        $leftover = Get-ChildItem $root -Recurse -File -Include *.lua, *.json, *.md, *.ps1 -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\\.git\\|\\dist\\' -and $targetPaths -notcontains $_.FullName -and $_.FullName -ne $selfPath } |
            Select-String -SimpleMatch $old -ErrorAction SilentlyContinue
        if ($leftover) {
            Write-Host ""
            Write-Host "   提示: 旧版本号 $old 仍出现在以下位置（历史记录或注释，按需处理）：" -ForegroundColor Yellow
            $leftover | ForEach-Object { Write-Host "     $($_.Path):$($_.LineNumber)" -ForegroundColor Yellow }
        }
    }
}
Write-Host ""
