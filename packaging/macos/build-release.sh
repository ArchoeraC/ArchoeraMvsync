#!/usr/bin/env bash
# =====================================================================
#  ArchoeraMvsync macOS 发布打包（**macOS 专用**，从零到发布资产一条龙）
#
#  设计原则：macOS 有自己的工具链 / 架构 / 签名语义，不与 Linux 脚本混用，
#  也不依赖 CI 里的内联 bash 片段。本脚本只允许在 macOS 上运行，只使用
#  macOS 自带工具（Xcode CLT 的 otool / install_name_tool / codesign /
#  lipo / hdiutil / ditto / xcrun）与 Homebrew 的 dylibbundler。
#
#  shell：macOS 自带 /bin/bash 永远是 3.2（Apple 因 GPLv3 不升级），因此
#  本脚本只用 3.2 语法：无 mapfile / 关联数组 / ${v^^}，且不在 set -u 下
#  展开可能为空的数组。CI 里也显式用 bash（= /bin/bash 3.2）执行。
#
#  步骤：
#    bundle    .app 组装：拷入 native/、dylibbundler 收拢 FFmpeg/TagLib、
#              install_name 归一化为 @loader_path、许可文本、公钥、ad-hoc 重签、
#              归一化文件权限、生成原生完整性清单
#    verify    依赖守卫（架构单一 / 无构建机绝对路径 / 无 OpenSSL·libcurl /
#              @loader_path·@rpath 可解析 / 清单齐全）+ 文件权限守卫 +
#              dyld 实际 dlopen 每个 FFI 库
#    package   DMG（拖拽安装，含「应用程序」链接与首次打开说明）+ zip（ditto）
#    all       bundle → verify → package；**任一步失败即整体失败**
#
#  注意：不使用 `do_bundle; do_verify; do_package` 这种分号序列——最后一条
#  命令的退出码会掩盖前面步骤的失败。
#
#  usage:
#    bash packaging/macos/build-release.sh bundle  --arch arm64 [--app <path>]
#    bash packaging/macos/build-release.sh verify  --arch x86_64 [--app <path>]
#    bash packaging/macos/build-release.sh package --arch arm64 [--version 1.0.6]
#    bash packaging/macos/build-release.sh all     --arch arm64
#
#  environment:
#    ARCH --app <path>   .app path (defaults to the Flutter release output)
#    --version <ver>     version (defaults to the version in app/pubspec.yaml)
#    SKIP_DMG=1          package stage produces only the zip
#    ARCHOERA_SKIP_DLOPEN=1  verify skips the real dyld load (static checks only)
#
#  exit codes: 0 ok; 1 check/package failed; 2 usage error or not on macOS.
# =====================================================================
set -euo pipefail

APP_NAME="ArchoeraMvsync"
BIN="archoera_mvsync"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "error: this script only runs on macOS (needs otool / codesign / hdiutil)" >&2
  exit 2
fi

# packaging/macos/ → 仓库根
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

usage() {
  sed -n '/^#  usage:/,/^#  environment:/p' "${BASH_SOURCE[0]}" | sed 's/^#  \{0,2\}//'
  exit 2
}

step="${1:-}"
[ -n "$step" ] || usage
shift

app=""
arch=""
version=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --app) [ "$#" -ge 2 ] || usage; app="$2"; shift 2 ;;
    --arch) [ "$#" -ge 2 ] || usage; arch="$2"; shift 2 ;;
    --version) [ "$#" -ge 2 ] || usage; version="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$app" ] || app="$ROOT/app/build/macos/Build/Products/Release/$BIN.app"

default_arch() {
  case "$(uname -m)" in
    arm64) echo "arm64" ;;
    x86_64) echo "x86_64" ;;
    *) echo "arm64" ;;
  esac
}
[ -n "$arch" ] || arch="$(default_arch)"
case "$arch" in
  arm64|x86_64) ;;
  *) echo "error: --arch only supports arm64 / x86_64 (got ${arch})" >&2; exit 2 ;;
esac

if [ -z "$version" ]; then
  version="$(grep '^version:' "$ROOT/app/pubspec.yaml" | awk '{print $2}' | cut -d+ -f1)"
fi

log() { echo "[macos] $*"; }
die() { echo "::error::$*" >&2; exit 1; }

require_tools() {
  missing=""
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
  done
  [ -z "$missing" ] || die "missing tools:${missing} (Xcode Command Line Tools / Homebrew)"
}

# 单一架构名（arm64 / x86_64）；非单架构时原样返回（供报错展示）。
macho_arch() {
  got="$(lipo -archs "$1" 2>/dev/null || true)"
  if [ -z "$got" ]; then
    # lipo 不可用时退回 file(1)
    desc="$(file -b "$1" 2>/dev/null || true)"
    case "$desc" in
      *universal*|*"fat file"*) got="universal" ;;
      *arm64*) got="arm64" ;;
      *x86_64*) got="x86_64" ;;
    esac
  fi
  printf '%s' "$got"
}

app_paths() {
  native="$app/Contents/native"
  exe="$app/Contents/MacOS/$BIN"
}

# ─────────────────── install_name 归一化（内置）───────────────────
# dylibbundler 只处理 -x 指定的库；downloader / songloft / log / platform /
# scanner / indexer 等模块的 install_name 仍带构建机路径，用户机加载必失败。
# 统一把 LC_ID_DYLIB 与同目录可解析的 LC_LOAD_DYLIB 改写为 @loader_path/<name>。
normalize_loadpaths() {
  native_dir="$1"
  nerrors=0
  nchanged=0

  is_build_path() {
    case "$1" in
      @*) return 1 ;;
      /usr/lib/* | /System/Library/* | /System/iOSSupport/* | /bin/*) return 1 ;;
      /*) return 0 ;;
      *) return 1 ;;
    esac
  }

  for dylib in "$native_dir"/*.dylib; do
    [ -e "$dylib" ] || continue
    file -b "$dylib" 2>/dev/null | grep -q 'Mach-O' || continue
    base="$(basename "$dylib")"

    cur_id="$(otool -D "$dylib" 2>/dev/null | tail -n +2 | head -1 || true)"
    want_id="@loader_path/$base"
    if [ -n "$cur_id" ] && [ "$cur_id" != "$want_id" ]; then
      case "$cur_id" in
        @rpath/* | @executable_path/* | /*)
          if is_build_path "$cur_id" || [ "${cur_id#@rpath/}" != "$cur_id" ] || [ "${cur_id#@executable_path/}" != "$cur_id" ]; then
            install_name_tool -id "$want_id" "$dylib"
            echo "  id   $base: $cur_id → $want_id"
            nchanged=$((nchanged + 1))
          fi
          ;;
      esac
    fi

    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      [ "$ref" = "$cur_id" ] && continue
      case "$ref" in
        @loader_path/* | @executable_path/*) continue ;;
        /usr/lib/* | /System/Library/* | /System/iOSSupport/*) continue ;;
      esac

      dep_base="$(basename "$ref")"
      if is_build_path "$ref"; then
        if [ -e "$native_dir/$dep_base" ]; then
          install_name_tool -change "$ref" "@loader_path/$dep_base" "$dylib"
          echo "  dep  $base: $ref → @loader_path/$dep_base"
          nchanged=$((nchanged + 1))
        else
          echo "::error::$base: dependency $ref is not inside native/ (bundle it with dylibbundler or embed it first)" >&2
          nerrors=$((nerrors + 1))
        fi
        continue
      fi

      if [ "${ref#@}" = "$ref" ] && [ -e "$native_dir/$dep_base" ]; then
        install_name_tool -change "$ref" "@loader_path/$dep_base" "$dylib"
        echo "  dep  $base: $ref → @loader_path/$dep_base"
        nchanged=$((nchanged + 1))
      fi
    done < <(otool -L "$dylib" 2>/dev/null | tail -n +2 | awk '{print $1}')
  done

  [ "$nerrors" -eq 0 ] || die "install_name normalization failed: $nerrors error(s)"
  log "install_name normalization done: $nchanged rewrite(s)"
}

# ──────────────────── Mach-O 依赖守卫（内置）────────────────────
# 1) 每个 LC_LOAD_DYLIB 必须是系统库 / @loader_path·@executable_path 相对路径
#    （且目标存在）/ 同目录内嵌库 / 自身 install_name；
# 2) 禁止构建机绝对路径（/Users/…、/opt/homebrew/…、/usr/local/…）；
# 3) 禁止包内出现 libssl/libcrypto/libcurl（含 libcrypto.N.dylib 改名副本）；
# 4) @rpath 必须能解析到包内；5) native/ 下每个 Mach-O 只允许目标架构；
# 6) 关键文件齐全且原生清单覆盖全部 dylib。
verify_deps() {
  app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
  app_paths
  errors=0
  system_refs=()

  fail() {
    echo "::error::$*" >&2
    errors=$((errors + 1))
  }
  is_macho() { file -b "$1" 2>/dev/null | grep -q 'Mach-O'; }
  is_system_path() {
    case "$1" in
      /usr/lib/* | /System/Library/* | /System/iOSSupport/* | /bin/*) return 0 ;;
      *) return 1 ;;
    esac
  }
  is_build_path() {
    case "$1" in
      @*) return 1 ;;
      /*) return 0 ;;
      *) return 1 ;;
    esac
  }
  is_forbidden() {
    case "$(basename "$1")" in
      libssl* | libcrypto* | libcurl*) return 0 ;;
      *) return 1 ;;
    esac
  }
  macho_arch() {
    got="$(lipo -archs "$1" 2>/dev/null || true)"
    if [ -z "$got" ]; then
      desc="$(file -b "$1" 2>/dev/null || true)"
      case "$desc" in
        *universal* | *"fat file"*) got="universal" ;;
        *arm64*) got="arm64" ;;
        *x86_64*) got="x86_64" ;;
      esac
    fi
    printf '%s' "$got"
  }
  id_name() { otool -D "$1" 2>/dev/null | tail -n +2 | head -1; }
  rpaths_of() {
    otool -l "$1" 2>/dev/null | awk '
      /cmd LC_RPATH/ { want=1; next }
      want && /path / { print $2; want=0 }'
  }
  resolve_refs() {
    rdir="$1"
    rref="$2"
    robj="$3"
    case "$rref" in
      @loader_path/*) printf '%s\n' "$rdir/${rref#@loader_path/}" ;;
      @executable_path/*) printf '%s\n' "$app/Contents/MacOS/${rref#@executable_path/}" ;;
      @rpath/*)
        while IFS= read -r rp; do
          [ -n "$rp" ] || continue
          case "$rp" in
            @loader_path*) printf '%s\n' "$rdir/${rp#@loader_path}/${rref#@rpath/}" ;;
            @executable_path)
              printf '%s\n' "$app/Contents/MacOS/${rref#@rpath/}"
              ;;
            @executable_path/*)
              printf '%s\n' "$app/Contents/MacOS/${rp#@executable_path}/${rref#@rpath/}"
              ;;
          esac
        done < <(rpaths_of "$robj")
        ;;
      /*) printf '%s\n' "$rref" ;;
      *) printf '%s\n' "$rdir/$rref" ;;
    esac
  }

  require_file() { [ -e "$1" ] || fail "required release file missing: ${1#"$app"/}"; }
  require_file "$exe"
  require_file "$native/archoera-audio-engine"
  require_file "$native/archoera-vault"
  require_file "$native/libarchoera_mediaengine.dylib"
  require_file "$native/libarchoera_scraper.dylib"
  require_file "$native/scanner-ffi.dylib"
  require_file "$native/indexer-ffi.dylib"
  require_file "$native/libe_sqlite3.dylib"
  require_file "$native/ARCHOERA-NATIVE-MANIFEST.txt"

  file_list="$(mktemp "${TMPDIR:-/tmp}/archoera-macos-guard.XXXXXX")"
  trap 'rm -f "$file_list"' EXIT
  find "$app/Contents/MacOS" "$native" -type f 2>/dev/null | LC_ALL=C sort > "$file_list" || true

  while IFS= read -r f; do
    [ -n "$f" ] || continue
    is_macho "$f" || continue
    rel="${f#"$app"/}"
    fdir="$(dirname "$f")"

    bundled_forbidden=0
    if is_forbidden "$f"; then
      fail "$rel: bundle contains $(basename "$f") (encryption/HTTP is an embedded Rust static stack, OpenSSL/libcurl must not be bundled)"
      bundled_forbidden=1
    fi

    archs="$(macho_arch "$f")"
    if [ -n "$arch" ] && [ "$archs" != "$arch" ]; then
      fail "$rel: architecture is '${archs:-<unknown>}', expected '$arch'"
    fi

    self_id="$(id_name "$f")"

    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      dep_base="$(basename "$ref")"

      if [ "$bundled_forbidden" -eq 1 ]; then
        continue    # 自身副本已按「包内出现」报过
      fi
      if is_forbidden "$ref"; then
        fail "$rel: forbidden dependency ${ref} (OpenSSL/libcurl must be an embedded Rust static stack)"
        continue
      fi

      [ -n "$self_id" ] && [ "$ref" = "$self_id" ] && continue
      if [ "${ref#@}" = "$ref" ] && [ "${ref#/}" = "$ref" ] && [ "$dep_base" = "$(basename "$f")" ]; then
        continue    # 裸名指向自己
      fi

      if is_system_path "$ref"; then
        system_refs+=("$dep_base")
        continue
      fi
      if is_build_path "$ref"; then
        fail "$rel: contains build-machine absolute path ${ref} (absent on user machines; rewrite to @loader_path or embed it)"
        continue
      fi

      cands="$(resolve_refs "$fdir" "$ref" "$f")"
      if [ -z "$cands" ]; then
        fail "$rel: @rpath reference $ref cannot be resolved (dylib lacks LC_RPATH or rpath points to the build machine)"
        continue
      fi
      found=0
      first=""
      while IFS= read -r c; do
        [ -n "$c" ] || continue
        [ -z "$first" ] && first="$c"
        if [ -e "$c" ]; then
          found=1
          break
        fi
      done <<CANDLIST
$cands
CANDLIST
      if [ "$found" -eq 0 ]; then
        fail "$rel: dependency $ref cannot be resolved (missing ${first#"$app"/} in the bundle)"
      fi
    done < <(otool -L "$f" 2>/dev/null | tail -n +2 | awk '{print $1}')
  done < "$file_list"

  manifest="$native/ARCHOERA-NATIVE-MANIFEST.txt"
  if [ -f "$manifest" ]; then
    for f in "$native"/*.dylib; do
      [ -e "$f" ] || continue
      grep -q "  $(basename "$f")\$" "$manifest" \
        || fail "native manifest is missing $(basename "$f") (not covered)"
    done
  fi

  [ "$errors" -eq 0 ] || die "macOS dependency guard failed: $errors error(s)"

  sysdeps="$app/Contents/ARCHOERA-SYSTEM-DEPS.txt"
  if [ "${#system_refs[@]}" -gt 0 ]; then
    printf '%s\n' "${system_refs[@]}" | sed '/^$/d' | LC_ALL=C sort -u > "$sysdeps"
  else
    : > "$sysdeps"
  fi
  log "dependency guard passed: $(grep -c . "$sysdeps" 2>/dev/null || echo 0) system library references, arch $arch"
}

# ───────────────────────────── bundle ─────────────────────────────
do_bundle() {
  require_tools otool install_name_tool codesign lipo dylibbundler file
  [ -d "$app" ] || die ".app not found: ${app} (run flutter build macos --release first)"
  app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
  app_paths

  log "bundle: ${app}（${arch}）"
  mkdir -p "$native"

  copy_optional() {
    # $1 = 源路径通配；无匹配时跳过而不报错（部分模块在特定配置下不产出）
    for f in $1; do
      [ -e "$f" ] || continue
      cp -R "$f" "$native/"
    done
  }

  copy_optional "$ROOT/app/core/audio-engine/build/archoera-audio-engine"
  copy_optional "$ROOT/app/core/audio-engine/build/*.dylib"
  copy_optional "$ROOT/app/core/scanner/build/*.dylib"
  copy_optional "$ROOT/app/core/indexer/build/indexer-ffi.dylib"
  copy_optional "$ROOT/app/core/scraper/build/*.dylib"
  copy_optional "$ROOT/app/core/songloft/build/*.dylib"
  copy_optional "$ROOT/app/core/vault-rs/build/archoera-vault"
  # libe_sqlite3：scanner 通常会带，缺失时由 indexer 兜底（同名同版本）
  if [ ! -f "$native/libe_sqlite3.dylib" ]; then
    copy_optional "$ROOT/app/core/indexer/build/libe_sqlite3.dylib"
  fi

  # 收拢运行库：引擎 FFmpeg / scraper TagLib / 引擎子进程的公共库
  for lib in libarchoera_mediaengine.dylib libarchoera_scraper.dylib; do
    [ -f "$native/$lib" ] || continue
    log "dylibbundler: $lib"
    dylibbundler -of -b -x "$native/$lib" -d "$native" -p @loader_path
  done
  if [ -f "$native/archoera-audio-engine" ]; then
    log "dylibbundler: archoera-audio-engine (self-built minimal FFmpeg)"
    dylibbundler -of -b -x "$native/archoera-audio-engine" -d "$native" -p @loader_path
    codesign --force --sign - "$native/archoera-audio-engine"
  fi
  [ -f "$native/archoera-vault" ] && codesign --force --sign - "$native/archoera-vault"

  # install_name 归一化：dylibbundler 只覆盖上面几个库，其余模块
  # （downloader / songloft / log / platform / scanner / indexer …）的
  # install_name 仍带 /Users/... 构建机路径，用户机加载必失败。
  log "install_name normalization"
  normalize_loadpaths "$native"

  # dylibbundler / install_name_tool 改写 Mach-O 头页（LC_ID_DYLIB /
  # LC_LOAD_DYLIB）会让链接器签名失效；arm64 上 dyld 加载时校验代码页，
  # 第 0 页不匹配即拒载（播放/刮削直接崩，Gatekeeper 也可能判「已损坏」）。
  # `codesign --deep` **不会**遍历 Contents/native/ 下的散装 dylib，
  # 必须在这里逐个重签（2026-11-19 用户反馈里的两处签名缺陷即此）。
  log "re-signing Mach-O files under native/ (libraries whose header was rewritten)"
  for f in "$native"/*; do
    [ -f "$f" ] || continue
    case "$(file -b "$f")" in
      *Mach-O*) codesign --force --sign - "$f" ;;
    esac
  done

  # LGPL 合规：FFmpeg / TagLib 许可文本 + 聚合声明
  bash "$ROOT/app/core/bundle-licenses.sh" "$app/Contents"

  # 防伪公钥随包分发（私钥绝不入库/入包）
  mkdir -p "$app/Contents/Resources"
  cp "$ROOT/app/tool/watermark_pub.pem" "$app/Contents/Resources/ARCHOERA_PUBKEY.pem"

  # 完整性清单必须在 dylibbundler / 逐库重签 **之后**生成（二者改写字节），
  # 但必须在整包签名**之前**写入 Contents —— 清单是 `.app` 的 sealed resource，
  # 签名后再新增会让 `codesign --verify` 报 "a sealed resource is missing or
  # invalid"（用户机上即「已损坏」）。
  # 清掉可能残留的旧清单/旧签名（本地重复 bundle 时避免旧签名绑到新清单）。
  rm -f "$native/ARCHOERA-NATIVE-MANIFEST.txt" "$native/ARCHOERA-NATIVE-MANIFEST.sig1"
  sh "$ROOT/app/tool/gen_native_manifest.sh" "$native" "$exe"

  # 权限归一化（最小权限）：.app 内不得有组/其他用户写位（本地文件复制
  # 可能带入 0666/0777）。可执行文件 0755，其余 0644（脚本本身也要可执行）。
  # 只改权限不改内容：不影响已生成的完整性清单摘要。
  log "normalizing permissions (drop group/other write bits)"
  find "$app" -type d -exec chmod 755 {} +
  find "$app" -type f -perm -u+x -exec chmod 755 {} +
  find "$app" -type f ! -perm -u+x -exec chmod 644 {} +

  # 新增/改写 dylib 使原 ad-hoc 签名失效（Apple Silicon 拒载未签名 dylib）→ 重签整包
  log "codesign --deep --sign -"
  codesign --force --deep --sign - "$app"
  log "bundle done"
}

# ───────────────────────────── verify ─────────────────────────────
do_verify() {
  app_paths
  [ -d "$app" ] || die ".app not found: $app"
  app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
  app_paths

  log "verify: dependency guard (--arch ${arch})"
  verify_deps

  require_tools codesign lipo otool

  # verify_deps 会写入 Contents/ARCHOERA-SYSTEM-DEPS.txt（随包分发的系统依赖
  # 清单）。它同样是 `.app` 的 sealed resource，签名后新增会让最终
  # `codesign --verify` 失败；故写入后重签整包，再继续签名校验。
  log "verify: re-signing the whole bundle after writing the system dependency list"
  codesign --force --deep --sign - "$app"
  fail=0

  # 单架构：主程序 / Flutter 引擎 / 全部 native 产物
  check_arch() {
    f="$1"
    if [ ! -f "$f" ]; then
      echo "::error::missing file: ${f#"$app"/}"
      fail=1
      return 0
    fi
    got="$(macho_arch "$f")"
    if [ "$got" != "$arch" ]; then
      echo "::error::${f#"$app"/} has architecture '$got', expected '$arch'"
      fail=1
    fi
  }
  check_arch "$exe"
  check_arch "$app/Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS"
  for f in "$native/archoera-audio-engine" "$native/archoera-vault"; do
    [ -e "$f" ] && check_arch "$f"
  done
  for f in "$native"/*.dylib; do
    [ -e "$f" ] || continue
    check_arch "$f"
  done
  [ "$fail" -eq 0 ] || die "architecture check failed"

  # dyld 实际加载：验证 @loader_path 依赖、install_name 与 SQLite 伴随库
  if [ "${ARCHOERA_SKIP_DLOPEN:-0}" != "1" ]; then
    log "dyld loading every FFI library"
    python3 - "$native" <<'PY' || die "an FFI library failed to load"
import ctypes
import os
import sys

native = sys.argv[1]
failed = []
for name in sorted(os.listdir(native)):
    if not name.endswith(".dylib"):
        continue
    try:
        ctypes.CDLL(os.path.join(native, name))
    except OSError as exc:
        failed.append("%s: %s" % (name, exc))
if failed:
    print("::error::these FFI libraries failed to load:")
    for item in failed:
        print(item)
    sys.exit(1)
PY
  fi

  # 关键伴随库：NativeAOT 的 indexer/scanner 按名 dlopen libe_sqlite3
  for f in indexer-ffi.dylib scanner-ffi.dylib libe_sqlite3.dylib; do
    [ -f "$native/$f" ] || die "native/$f was not packaged (see the module output of the bundle step)"
  done
  grep -q 'indexer-ffi.dylib' "$native/ARCHOERA-NATIVE-MANIFEST.txt" \
    || die "integrity manifest is missing indexer-ffi.dylib"
  # 清单必须覆盖 native/ 下每个常规文件（含 Mach-O 与数据文件），否则运行期
  # 按 basename 查表会 fail-closed 或整包退回「无清单」。
  manifest="$native/ARCHOERA-NATIVE-MANIFEST.txt"
  [ -f "$manifest" ] || die "integrity manifest missing: Contents/native/ARCHOERA-NATIVE-MANIFEST.txt"
  for f in "$native"/*; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    [ "$base" = "ARCHOERA-NATIVE-MANIFEST.txt" ] && continue
    [ "$base" = "ARCHOERA-NATIVE-MANIFEST.sig1" ] && continue
    case "$base" in ARCHOERA-NATIVE-MANIFEST.txt.tmp.*) continue ;; esac
    grep -q "  ${base}\$" "$manifest" || die "integrity manifest is missing ${base}"
  done

  # 权限守卫（最小权限）：.app 内不得带组/其他写位；可执行文件须可执行。
  log "permission guard (group/other write bits)"
  bad_perm="$(find "$app" -type f -perm -022 -print 2>/dev/null | head -20 || true)"
  if [ -n "$bad_perm" ]; then
    echo "::error::these .app files are writable by group/others:" >&2
    printf '%s\n' "$bad_perm" >&2
    die "fix the .app file permissions (expected 0644 or 0755) and rerun bundle"
  fi

  # 代码签名自洽性：ad-hoc 签名过不了 Gatekeeper（下载后需用户放行），但
  # **必须自洽**——一旦资源封印/嵌套 cdhash 不匹配，用户那边看到的正是
  # 「已损坏，无法打开」（2026-11-19 反馈的排查起点，当时产物实际是好的）。
  log "codesign --verify --deep --strict"
  if ! codesign --verify --deep --strict --verbose=2 "$app"; then
    die "codesign verification failed: such artifacts show as damaged on user machines"
  fi
  if codesign -dv "$app" 2>&1 | grep -qi 'adhoc'; then
    log "signature type: ad-hoc (not notarized; first launch needs a user override, see the bundled 首次打开说明.txt)"
  fi

  # 散装 dylib 的签名 `--deep` 不覆盖：逐个 `codesign --verify --strict`。
  # 曾经漏签 → 第 0 页哈希不符 → arm64 dyld 拒载（且 Gatekeeper 可能判损坏）。
  log "codesign --verify --strict (every Mach-O under native/)"
  for f in "$native"/*; do
    [ -f "$f" ] || continue
    case "$(file -b "$f")" in
      *Mach-O*)
        if ! codesign --verify --strict "$f"; then
          die "native/$(basename "$f") signature is inconsistent (not re-signed after rewriting)"
        fi
        ;;
    esac
  done

  log "verify done (${arch})"
}

# ───────────────────────────── package ────────────────────────────
do_package() {
  require_tools ditto hdiutil
  [ -d "$app" ] || die ".app not found: $app"
  app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"

  # 若 native/ 已带 key1 分离签名（release：签名阶段注入后再交本阶段打包），
  # 该 .sig1 是 .app 初始 ad-hoc 签名之后的 sealed resource；打包前重签整包，
  # 否则 codesign --verify / arm64 dyld 会报资源封印不匹配。
  if [ -f "$app/Contents/native/ARCHOERA-NATIVE-MANIFEST.sig1" ]; then
    log "package: signed integrity manifest detected, re-signing the .app ad-hoc"
    codesign --force --deep --sign - "$app"
    codesign --verify --deep --strict "$app" \
      || die "ad-hoc signature verification failed after injecting .sig1"
  fi

  dist="$ROOT/dist/macos"
  mkdir -p "$dist"
  base="$dist/$APP_NAME-$version-macos-$arch"
  rm -f "$base.dmg" "$base.zip" "$base.dmg.sig1" "$base.zip.sig1" "$base.info.txt"

  work="$(mktemp -d "${TMPDIR:-/tmp}/archoera-pkg.XXXXXX")"
  stage="$work/stage"
  zipstage="$work/zipstage"
  mkdir -p "$stage" "$zipstage"

  # 说明文本：DMG 与 zip **都**放一份（仅 DMG 有说明时，zip 用户看不到）。
  # 顺序按用户实际最常遇到的提示排：「已损坏」在前（macOS 14+ 对带隔离属性
  # 的 ad-hoc 签名应用常直接报这个，不是文件损坏）。
  cat > "$stage/首次打开说明.txt" <<'NOTE'
ArchoeraMvsync（macOS）首次打开说明
==================================

本构建未使用 Apple Developer ID 签名与公证（项目未购买付费证书），
从网络下载后 macOS Gatekeeper 会拦截。按提示类型处理：

一、提示「已损坏，无法打开」/「移到废纸篓」
   这是下载带来的隔离属性（quarantine）导致的，**文件并没有损坏**。
   打开「终端」，把应用拖进「应用程序」后执行：
     xattr -dr com.apple.quarantine /Applications/ArchoeraMvsync.app
   还没移动的话，把上面的路径换成实际位置，例如：
     xattr -dr com.apple.quarantine ~/Downloads/ArchoeraMvsync.app
   然后重新双击打开。

二、提示「无法验证开发者」/「Apple 无法检查是否包含恶意软件」
   1. 在访达里右键（或 Control+点击）ArchoeraMvsync →「打开」，
      在弹窗中再点一次「打开」；
   2. 或打开「系统设置 → 隐私与安全性」，在页面底部点「仍要打开」。

放行一次后，之后双击即可正常运行。

三、如果是从 QQ / 微信 / 网盘接收的压缩包
   这类客户端自带的解压可能丢掉符号链接、或往包里写入 Finder 信息，
   应用会被判定为「已损坏」，此时只去 quarantine 是修不好的。
   优先用 DMG：双击挂载后，把 ArchoeraMvsync 拖进「应用程序」。
   只能用 zip 时，请在「终端」里解压（保留符号链接与权限）：
     ditto -x -k ~/Downloads/ArchoeraMvsync-*-macos-arm64.zip /Applications
   不要用第三方解压工具。
   如果已经被解压坏了，可再执行一次（清掉全部扩展属性）：
     xattr -cr /Applications/ArchoeraMvsync.app

架构：Apple 芯片选 arm64，Intel 选 x64。
校验：发布资产带 .sig1 分离签名与公钥，校验方法见仓库 app/tool/verify_release.sh。

项目主页：https://github.com/ArchoeraC/ArchoeraMvsync
NOTE

  # zip：.app 与说明平铺在顶层（与 DMG 内同名），不带外层父目录。
  log "zip (ditto, keeps symlinks and exec bits; includes 首次打开说明.txt)"
  ditto "$app" "$zipstage/$APP_NAME.app"
  cp "$stage/首次打开说明.txt" "$zipstage/"
  ditto -c -k --sequesterRsrc "$zipstage" "$base.zip"
  log "zip: $base.zip ($(du -h "$base.zip" | cut -f1 | tr -d ' '))"

  printf 'bundle-id=com.archoera.archoeraMvsync\nversion=%s\narch=%s\n' \
    "$version" "$arch" > "$base.info.txt"

  if [ "${SKIP_DMG:-0}" = "1" ]; then
    rm -rf "$work"
    log "SKIP_DMG=1, skipping DMG"
    return 0
  fi

  ditto "$app" "$stage/$APP_NAME.app"
  ln -s /Applications "$stage/应用程序"

  log "hdiutil building the DMG"
  hdiutil create \
    -volname "$APP_NAME $version" \
    -srcfolder "$stage" \
    -ov -format UDZO -fs HFS+ \
    -quiet "$base.dmg"

  # 挂载回读：确认镜像里真有可执行的 .app
  mnt="$work/mnt"
  mkdir -p "$mnt"
  if ! hdiutil attach "$base.dmg" -nobrowse -readonly -mountpoint "$mnt" -quiet; then
    rm -rf "$work" "$base.dmg"
    die "DMG cannot be mounted (hdiutil attach failed)"
  fi
  if [ ! -x "$mnt/$APP_NAME.app/Contents/MacOS/$BIN" ]; then
    hdiutil detach "$mnt" -quiet || true
    rm -rf "$work" "$base.dmg"
    die "DMG is missing the executable $APP_NAME.app/Contents/MacOS/$BIN"
  fi
  hdiutil detach "$mnt" -quiet || true
  rm -rf "$work"

  log "dmg: $base.dmg ($(du -h "$base.dmg" | cut -f1 | tr -d ' '))"
  log "note: the ad-hoc signature is not notarized; users must allow the first launch manually (steps are in the bundled 首次打开说明.txt)"
}

case "$step" in
  bundle) do_bundle ;;
  verify) do_verify ;;
  package) do_package ;;
  all)
    # 显式串行 + 逐步失败即退出（不能用分号序列，退出码会被最后一个命令覆盖）
    do_bundle
    do_verify
    do_package
    ;;
  *) usage ;;
esac
