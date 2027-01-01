<#
.SYNOPSIS
  ArchoeraMvsync Windows 发布脚本（**Windows 专用，自包含**）。

.DESCRIPTION
  规则（AGENTS.md「禁止脚本混合」）：
    - Windows 的装配 / 校验 / 打包只在本文件与 packaging/windows/ 内，
      不调用其它平台的脚本，也不依赖 app/tool 下的检查脚本；
    - 只用 Windows 工具：PowerShell / Inno Setup (iscc) / 可选 dumpbin。

  子命令：
    bundle   检查 Flutter Release 目录并放入防伪公钥 + 重新生成原生完整性清单
    verify   必需文件齐全（kernel / mediaengine / scraper / scanner / indexer /
             e_sqlite3 / vault）+ 完整性清单覆盖与摘要校验 + 文件权限守卫（ACL）+
             可用时用 dumpbin 检查导入表只指向系统 DLL
    package  便携 zip + Inno Setup 安装器（默认 per-user 免 UAC）
    all      bundle → verify → package（任一步失败即整体失败）

  本脚本不含任何测试：测试全部在本地按 AGENTS.md「提交前必跑」执行。

.EXAMPLE
  pwsh -File packaging/windows/build-release.ps1 all
  pwsh -File packaging/windows/build-release.ps1 verify -Release app/build/windows/x64/runner/Release
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('bundle', 'verify', 'package', 'all')]
    [string]$Step = 'all',

    [string]$Release = 'app\build\windows\x64\runner\Release',
    [string]$OutDir = 'build\windows-extra',
    [string]$Version = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if (-not $IsWindows -and $env:OS -ne 'Windows_NT') {
    Write-Error '本脚本只能在 Windows 上运行（需要 Inno Setup / PowerShell）'
    exit 2
}

# packaging/windows/ → 仓库根
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root

function Write-Log([string]$Message) { Write-Host "[windows] $Message" }
function Stop-WithError([string]$Message) { Write-Host "::error::$Message"; exit 1 }

if (-not $Version) {
    $line = Select-String -Path 'app\pubspec.yaml' -Pattern '^version:' | Select-Object -First 1
    $Version = ($line.Line -split '\s+')[1].Trim()
}
# Inno 的 VersionInfoVersion 必须四段数字：1.0.6+4 → 1.0.6.4
$verParts = $Version -split '\+'
$verNum = if ($verParts.Count -ge 2) { "$($verParts[0]).$($verParts[1])" } else { "$($verParts[0]).0" }

function Invoke-Bundle {
    if (-not (Test-Path $Release)) {
        Stop-WithError "找不到 Flutter Release 目录：$Release（先跑 flutter build windows --release）"
    }
    # 防伪公钥随包分发（私钥绝不入库/入包）
    Copy-Item 'app\tool\watermark_pub.pem' (Join-Path $Release 'ARCHOERA_PUBKEY.pem') -Force
    # AGPL / 第三方许可随包（与 macOS / Linux 的 bundle-licenses.sh 对齐）
    $licDir = Join-Path $Release 'licenses'
    New-Item -ItemType Directory -Force -Path $licDir | Out-Null
    Copy-Item 'LICENSE' (Join-Path $licDir 'ArchoeraMvsync-LICENSE.txt') -Force
    Copy-Item 'THIRD-PARTY-NOTICES.md' (Join-Path $licDir 'THIRD-PARTY-NOTICES.md') -Force
    Get-ChildItem 'app\core' -Recurse -Filter 'THIRD-PARTY-LICENSES.md' | ForEach-Object {
        $module = Split-Path (Split-Path $_.FullName -Parent) -Leaf
        Copy-Item $_.FullName (Join-Path $licDir "$module-THIRD-PARTY-LICENSES.md") -Force
    }
    # 完整性清单兜底：CMake 的 install(CODE) 会在 install 阶段生成
    # native\ARCHOERA-NATIVE-MANIFEST.txt；但若构建走的是增量/旧缓存或
    # install 未重跑（清单缺失/过期），发布包会整包退回「开发态跳过校验」。
    # 这里以 Release 目录现状**重算**一遍（覆盖 native\ 全部文件 + exe 根
    # archoera_mvsync.exe / archoera_kernel.dll + data\app.so），与 CMake 口径一致。
    Write-Log 'bundle: 重新生成原生完整性清单（SEC-08）'
    $nativeDir = Join-Path $Release 'native'
    if (-not (Test-Path $nativeDir)) {
        Stop-WithError "缺少 native 目录：$nativeDir（CMake install 未产出原生模块）"
    }
    $manifestPath = Join-Path $nativeDir 'ARCHOERA-NATIVE-MANIFEST.txt'
    # 旧分离签名绑定旧清单，重生成前先清理（签名由 release 的 sign 阶段在打包前注入）
    Remove-Item (Join-Path $nativeDir 'ARCHOERA-NATIVE-MANIFEST.sig1') -Force -ErrorAction SilentlyContinue
    $lines = New-Object System.Collections.Generic.List[string]
    Get-ChildItem $nativeDir -File | ForEach-Object {
        if ($_.Name -eq 'ARCHOERA-NATIVE-MANIFEST.txt') { return }
        if ($_.Name -like 'ARCHOERA-NATIVE-MANIFEST.txt.tmp.*') { return }
        $h = (Get-FileHash -Algorithm SHA256 -Path $_.FullName).Hash.ToLowerInvariant()
        $lines.Add("$h  $($_.Name)")
    }
    foreach ($rel in @('archoera_mvsync.exe', 'archoera_kernel.dll', 'data\app.so')) {
        $p = Join-Path $Release $rel
        if (Test-Path $p -PathType Leaf) {
            $h = (Get-FileHash -Algorithm SHA256 -Path $p).Hash.ToLowerInvariant()
            $lines.Add("$h  $(Split-Path $p -Leaf)")
        }
    }
    $sorted = $lines | Sort-Object -Unique
    [System.IO.File]::WriteAllText(
        $manifestPath,
        (($sorted -join "`n") + "`n"),
        (New-Object System.Text.UTF8Encoding($false))
    )
    Write-Log "bundle: 完整性清单 $($sorted.Count) 项"
    Write-Log 'bundle 完成（native/ 由 CMake install 目标填充）'
}

function Invoke-Verify {
    if (-not (Test-Path $Release)) { Stop-WithError "找不到 Release 目录：$Release" }

    # 名称与 app/windows/CMakeLists.txt 的 install 目标一一对应：
    # archoera_kernel.dll 在 exe 根（Windows 加载器按 exe 目录解析），其余在 native/。
    $required = @(
        'archoera_mvsync.exe',
        'archoera_kernel.dll',
        'native\archoera_mediaengine.dll',
        'native\archoera_scraper.dll',
        'native\scanner-ffi.dll',
        'native\indexer-ffi.dll',
        'native\e_sqlite3.dll',
        'native\archoera-vault.exe',
        'licenses\ArchoeraMvsync-LICENSE.txt',
        'licenses\THIRD-PARTY-NOTICES.md'
    )
    $missing = @()
    foreach ($rel in $required) {
        $p = Join-Path $Release $rel
        if (-not (Test-Path $p)) { $missing += $rel }
    }
    if ($missing.Count -gt 0) {
        Stop-WithError ("缺少发布必需文件：" + ($missing -join ', '))
    }
    Write-Log "必需文件齐全（$($required.Count) 项）"

    # 完整性清单必须覆盖 native/ 下的 DLL（Dart 侧按清单 fail-closed 校验）
    $manifest = Join-Path $Release 'native\ARCHOERA-NATIVE-MANIFEST.txt'
    if (-not (Test-Path $manifest)) { Stop-WithError '缺少 native\ARCHOERA-NATIVE-MANIFEST.txt' }
    $manifestText = Get-Content $manifest -Raw
    Get-ChildItem (Join-Path $Release 'native') -Filter *.dll | ForEach-Object {
        if ($manifestText -notmatch [regex]::Escape("  $($_.Name)")) {
            Stop-WithError "完整性清单缺少 $($_.Name)"
        }
    }
    Write-Log '完整性清单覆盖 native/ 全部 DLL'

    # 完整性清单必须与现状一致（摘要逐项校验）：CMake 清单是 install 阶段
    # 生成的，若之后有文件被改写（如 public 公钥拷贝、DLL 覆盖），清单就过期。
    # 重算摘要比对：不一致直接失败（否则用户机运行期会 fail-closed 拒载）。
    $manifestEntries = @{}
    foreach ($line in ($manifestText -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $idx = $t.IndexOf('  ')
        if ($idx -le 0) { continue }
        $manifestEntries[$t.Substring($idx + 2).Trim()] = $t.Substring(0, $idx).Trim().ToLowerInvariant()
    }
    $badDigest = @()
    $covered = @()
    $nativeFiles = @(Get-ChildItem (Join-Path $Release 'native') -File)
    foreach ($f in $nativeFiles) {
        if ($f.Name -eq 'ARCHOERA-NATIVE-MANIFEST.txt') { continue }
        if ($f.Name -eq 'ARCHOERA-NATIVE-MANIFEST.sig1') { continue }
        if ($f.Name -like 'ARCHOERA-NATIVE-MANIFEST.txt.tmp.*') { continue }
        $h = (Get-FileHash -Algorithm SHA256 -Path $f.FullName).Hash.ToLowerInvariant()
        if (-not $manifestEntries.ContainsKey($f.Name)) {
            Stop-WithError "完整性清单缺 $($f.Name)（清单过期或未覆盖）"
        }
        if ($manifestEntries[$f.Name] -ne $h) { $badDigest += $f.Name }
        $covered += $f.Name
    }
    foreach ($name in @('archoera_mvsync.exe', 'archoera_kernel.dll')) {
        $p = Join-Path $Release $name
        if (-not (Test-Path $p -PathType Leaf)) { continue }
        $h = (Get-FileHash -Algorithm SHA256 -Path $p).Hash.ToLowerInvariant()
        if (-not $manifestEntries.ContainsKey($name)) { Stop-WithError "完整性清单缺 $name" }
        if ($manifestEntries[$name] -ne $h) { $badDigest += $name }
        $covered += $name
    }
    $appSo = Join-Path $Release 'data\app.so'
    if (Test-Path $appSo -PathType Leaf) {
        $h = (Get-FileHash -Algorithm SHA256 -Path $appSo).Hash.ToLowerInvariant()
        if (-not $manifestEntries.ContainsKey('app.so')) { Stop-WithError '完整性清单缺 app.so' }
        if ($manifestEntries['app.so'] -ne $h) { $badDigest += 'app.so' }
        $covered += 'app.so'
    }
    if ($badDigest.Count -gt 0) {
        Stop-WithError ("完整性清单摘要与现状不符（清单过期）：" + ($badDigest -join ', ') + '；请重跑 bundle 重新生成清单')
    }
    Write-Log "完整性清单摘要校验通过（覆盖 $($covered.Count) 项）"

    # 文件权限守卫（最小权限，Windows ACL）：发布目录内不得给 Users /
    # Everyone / Authenticated Users 组显式写权限（否则同机其他用户可替换
    # FFI DLL 与清单 → 运行期完整性校验的信任根被绕过）。
    # 只检查非继承的显式 ACE：继承 ACE 由上级目录（%LOCALAPPDATA%\Programs、
    # Program Files 或仓库工作区）决定，不在发布脚本控制范围——工作区里
    # Release 目录常继承到 Users 的写权限，把它当失败会误报。
    Write-Log '权限守卫（Users/Everyone 组显式写权限）'
    $widePrincipals = @('BUILTIN\Users', 'Everyone', 'NT AUTHORITY\Authenticated Users', 'S-1-5-32-545', 'S-1-1-0', 'S-1-5-11')
    # 写类权限位：写数据 0x2 / 追加 0x4 / 写扩展属性 0x8 / 写属性 0x10 /
    # 删除 0x10000 / 改权限 0x40000 / 改属主 0x80000；GENERIC_WRITE 0x40000000 与
    # GENERIC_ALL 0x10000000 也视为写（Some/FullControl 掩码会展开为具体位）。
    $writeMask = 0x2 -bor 0x4 -bor 0x8 -bor 0x10 -bor 0x10000 -bor 0x40000 -bor 0x80000
    $badPerm = @()
    foreach ($f in (Get-ChildItem $Release -Recurse -File)) {
        $acl = Get-Acl -Path $f.FullName
        foreach ($rule in $acl.Access) {
            if ($rule.IsInherited) { continue }
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
            $id = $rule.IdentityReference.Value
            $isWide = $false
            foreach ($p in $widePrincipals) {
                if ($id -eq $p -or $id -like "*\$p") { $isWide = $true; break }
            }
            if (-not $isWide) { continue }
            $rights = [int]$rule.FileSystemRights
            if (($rights -band $writeMask) -ne 0 -or ($rights -band 0x40000000) -ne 0 -or ($rights -band 0x10000000) -ne 0) {
                $badPerm += "$($f.FullName) → $id ($($rule.FileSystemRights))"
            }
        }
    }
    if ($badPerm.Count -gt 0) {
        Stop-WithError ("以下发布文件给普通用户组写权限（权限过大）：`n" + (($badPerm | Select-Object -First 20) -join "`n"))
    }
    Write-Log '文件权限守卫通过'

    # 导入表检查（dumpbin 可用时）：不得依赖构建机绝对路径的 DLL
    $dumpbin = Get-Command dumpbin.exe -ErrorAction SilentlyContinue
    if ($null -eq $dumpbin) {
        foreach ($base in @('C:\Program Files\Microsoft Visual Studio', 'C:\Program Files (x86)\Microsoft Visual Studio')) {
            if (Test-Path $base) {
                $hit = Get-ChildItem $base -Recurse -Filter dumpbin.exe -ErrorAction SilentlyContinue |
                    Select-Object -First 1
                if ($null -ne $hit) { $dumpbin = $hit; break }
            }
        }
    }
    if ($null -eq $dumpbin) {
        Write-Log '提示: 未找到 dumpbin，跳过导入表检查'
        return
    }

    $binaries = @(Get-ChildItem $Release -Filter *.exe) +
        @(Get-ChildItem $Release -Filter *.dll) +
        @(Get-ChildItem (Join-Path $Release 'native') -Filter *.dll)
    $bad = @()
    foreach ($bin in $binaries) {
        $imports = & $dumpbin /dependents $bin.FullName 2>$null
        foreach ($line in $imports) {
            $t = $line.Trim()
            if ($t -match '^[A-Za-z]:\\|^\\\\') { $bad += "$($bin.Name) → $t" }
        }
    }
    if ($bad.Count -gt 0) {
        Stop-WithError ("存在构建机绝对路径依赖：" + ($bad -join '; '))
    }
    Write-Log 'PE 导入表检查通过'
}

function Invoke-Package {
    if (-not (Test-Path $Release)) { Stop-WithError "找不到 Release 目录：$Release" }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

    # 便携 zip：Release 目录整体（含 native/、data/、插件 dll）
    $zip = Join-Path $OutDir "ArchoeraMvsync-$Version-windows-x64-portable.zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $Release '*') -DestinationPath $zip -Force
    Write-Log "portable zip: $zip"

    # Inno Setup 安装器（优先 PATH 内 iscc，其次 6.x 默认安装目录）
    $iscc = Get-Command iscc -ErrorAction SilentlyContinue
    if ($null -eq $iscc) {
        $candidates = @(
            'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
            'C:\Program Files\Inno Setup 6\ISCC.exe'
        )
        foreach ($c in $candidates) { if (Test-Path $c) { $iscc = $c; break } }
    } else {
        $iscc = $iscc.Source
    }
    if ($null -eq $iscc) { Stop-WithError '未找到 iscc（Inno Setup 6），无法生成安装器' }

    & $iscc "/DVersion=$Version" "/DVersionNumeric=$verNum" `
        "/DAppDir=$PWD\$Release" "/DOutputDir=$PWD\$OutDir" `
        'packaging\windows\archoera_mvsync.iss'
    if ($LASTEXITCODE -ne 0) { Stop-WithError "Inno Setup 失败（rc=$LASTEXITCODE）" }
    Write-Log 'Inno Setup 安装器完成'
}

switch ($Step) {
    'bundle' { Invoke-Bundle }
    'verify' { Invoke-Verify }
    'package' { Invoke-Package }
    'all' {
        Invoke-Bundle
        Invoke-Verify
        Invoke-Package
    }
}
