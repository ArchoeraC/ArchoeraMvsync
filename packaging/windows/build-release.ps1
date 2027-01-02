<#
.SYNOPSIS
  ArchoeraMvsync Windows release script (Windows-only, self-contained).

.DESCRIPTION
  Rules (AGENTS.md "no script mixing"):
    - assembling / verifying / packaging for Windows happens only in this file
      and packaging/windows/, never through another platform's script, and never
      through a checker script under app/tool;
    - Windows tools only: PowerShell / Inno Setup (iscc) / optional dumpbin.

  Subcommands:
    bundle   check the Flutter release directory, add the anti-tamper public key
             and regenerate the native integrity manifest
    verify   required files present (kernel / mediaengine / scraper / scanner /
             indexer / e_sqlite3 / vault) + integrity manifest coverage and digest
             check + file permission guard (ACL) + dumpbin import check, which
             must point at system DLLs only, when available
    package  portable zip + Inno Setup installer (per-user by default, no UAC)
    all      bundle -> verify -> package (any failing step fails the whole run)

  This script contains no tests: run them locally per AGENTS.md.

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
    Write-Error 'this script only runs on Windows (needs Inno Setup / PowerShell)'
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
        Stop-WithError "Flutter Release directory not found: $Release (run flutter build windows --release first)"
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
    Write-Log 'bundle: regenerating native integrity manifest (SEC-08)'
    $nativeDir = Join-Path $Release 'native'
    if (-not (Test-Path $nativeDir)) {
        Stop-WithError "native directory missing: $nativeDir (CMake install did not produce the native modules)"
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
    Write-Log "bundle: integrity manifest has $($sorted.Count) entries"
    Write-Log 'bundle done (native/ is filled by the CMake install target)'
}

function Invoke-Verify {
    if (-not (Test-Path $Release)) { Stop-WithError "Release directory not found: $Release" }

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
        Stop-WithError ("required release files missing: " + ($missing -join ', '))
    }
    Write-Log "required files present ($($required.Count) entries)"

    # 完整性清单必须覆盖 native/ 下的 DLL（Dart 侧按清单 fail-closed 校验）
    $manifest = Join-Path $Release 'native\ARCHOERA-NATIVE-MANIFEST.txt'
    if (-not (Test-Path $manifest)) { Stop-WithError 'native\ARCHOERA-NATIVE-MANIFEST.txt not found' }
    $manifestText = Get-Content $manifest -Raw
    Get-ChildItem (Join-Path $Release 'native') -Filter *.dll | ForEach-Object {
        if ($manifestText -notmatch [regex]::Escape("  $($_.Name)")) {
            Stop-WithError "integrity manifest is missing $($_.Name)"
        }
    }
    Write-Log 'integrity manifest covers every DLL in native/'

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
            Stop-WithError "integrity manifest is missing $($f.Name) (manifest stale or incomplete)"
        }
        if ($manifestEntries[$f.Name] -ne $h) { $badDigest += $f.Name }
        $covered += $f.Name
    }
    foreach ($name in @('archoera_mvsync.exe', 'archoera_kernel.dll')) {
        $p = Join-Path $Release $name
        if (-not (Test-Path $p -PathType Leaf)) { continue }
        $h = (Get-FileHash -Algorithm SHA256 -Path $p).Hash.ToLowerInvariant()
        if (-not $manifestEntries.ContainsKey($name)) { Stop-WithError "integrity manifest is missing $name" }
        if ($manifestEntries[$name] -ne $h) { $badDigest += $name }
        $covered += $name
    }
    $appSo = Join-Path $Release 'data\app.so'
    if (Test-Path $appSo -PathType Leaf) {
        $h = (Get-FileHash -Algorithm SHA256 -Path $appSo).Hash.ToLowerInvariant()
        if (-not $manifestEntries.ContainsKey('app.so')) { Stop-WithError 'integrity manifest is missing app.so' }
        if ($manifestEntries['app.so'] -ne $h) { $badDigest += 'app.so' }
        $covered += 'app.so'
    }
    if ($badDigest.Count -gt 0) {
        Stop-WithError ("integrity manifest digests do not match the current files (stale manifest): " + ($badDigest -join ', ') + '; rerun bundle to regenerate the manifest')
    }
    Write-Log "integrity manifest digest check passed ($($covered.Count) entries covered)"

    # 文件权限守卫（最小权限，Windows ACL）：发布目录内不得给 Users /
    # Everyone / Authenticated Users 组显式写权限（否则同机其他用户可替换
    # FFI DLL 与清单 → 运行期完整性校验的信任根被绕过）。
    # 只检查非继承的显式 ACE：继承 ACE 由上级目录（%LOCALAPPDATA%\Programs、
    # Program Files 或仓库工作区）决定，不在发布脚本控制范围——工作区里
    # Release 目录常继承到 Users 的写权限，把它当失败会误报。
    Write-Log 'permission guard (explicit write permission for Users/Everyone groups)'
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
        Stop-WithError ("these release files grant write permission to normal user groups (permissions too wide):`n" + (($badPerm | Select-Object -First 20) -join "`n"))
    }
    Write-Log 'file permission guard passed'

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
        Write-Log 'note: dumpbin not found, skipping the import table check'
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
        Stop-WithError ("build-machine absolute path dependencies found: " + ($bad -join '; '))
    }
    Write-Log 'PE import table check passed'
}

function Invoke-Package {
    if (-not (Test-Path $Release)) { Stop-WithError "Release directory not found: $Release" }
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
    if ($null -eq $iscc) { Stop-WithError 'iscc not found (Inno Setup 6), cannot build the installer' }

    & $iscc "/DVersion=$Version" "/DVersionNumeric=$verNum" `
        "/DAppDir=$PWD\$Release" "/DOutputDir=$PWD\$OutDir" `
        'packaging\windows\archoera_mvsync.iss'
    if ($LASTEXITCODE -ne 0) { Stop-WithError "Inno Setup failed (rc=$LASTEXITCODE)" }
    Write-Log 'Inno Setup installer done'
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
