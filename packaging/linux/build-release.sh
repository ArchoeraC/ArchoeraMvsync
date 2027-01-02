#!/usr/bin/env bash
# =====================================================================
#  ArchoeraMvsync Linux 发布脚本（**Linux 专用，自包含**）
#
#  规则（AGENTS.md「禁止脚本混合」）：
#    - 平台构建/装配/校验/打包只在本文件与 packaging/linux/ 内，不调用其它
#      平台的脚本，也不依赖 app/tool 下的检查脚本；
#    - 只用 Linux 工具：readelf / ldd / patchelf / file / Xvfb。
#
#  子命令：
#    build    原生模块（app/core/build-linux.sh）→ pub get → analyze → flutter build
#    prepare  收拢自包含运行库（RUNPATH=$ORIGIN）+ 许可文本 + 防伪公钥 +
#             实体化 FFmpeg SONAME / 符号链接 + 生成完整性清单 + 归一化文件权限
#    guard    静态依赖守卫：NEEDED / $ORIGIN / 内嵌库实际解析位置 / SONAME /
#             libssl·libcrypto·libcurl 禁止项 / 伴随库；产出
#             ARCHOERA-DEPENDENCIES.txt
#    deb-deps 校验 deb control 的 Depends 在构建机 apt 索引里可安装
#             （防空包名/虚拟包：如 Ubuntu 24.04 起的 *t64 改名）
#    verify   guard + 关键伴随库在包内 + 完整性清单覆盖 + 文件权限守卫 +
#             Xvfb 下真实启动冒烟（LD_BIND_NOW）
#    smoke-appimage  对最终 .AppImage 做启动冒烟（--appimage-extract-and-run，
#                    无需 FUSE）
#    all      build → prepare → verify（任一步失败即整体失败）
#
#  本脚本**不含任何测试**：flutter test / cargo test / ctest 等全部在本地按
#  AGENTS.md「提交前必跑」执行，CI 只做编译、守卫与打包。
#
#  usage:
#    bash packaging/linux/build-release.sh all
#    bash packaging/linux/build-release.sh guard  --bundle <dir>
#    bash packaging/linux/build-release.sh verify --bundle <dir>
#    bash packaging/linux/build-release.sh deb-deps --control <control file>
#    bash packaging/linux/build-release.sh smoke-appimage --appimage <file>
#    SKIP_BUILD=1 bash packaging/linux/build-release.sh all
#    ARCHOERA_SMOKE_SECONDS=15   smoke run survival seconds
#
#  exit codes: 0 ok; 1 check/build failed; 2 usage error or not on Linux.
# =====================================================================
set -euo pipefail

if [ "$(uname -s)" != "Linux" ]; then
  echo "error: this script only runs on Linux (needs readelf / ldd / patchelf / Xvfb)" >&2
  exit 2
fi

# packaging/linux/ → 仓库根
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUNDLE_DEFAULT="$ROOT/app/build/linux/x64/release/bundle"

# 系统库允许清单：仅 ABI 稳定、必须与系统共享的库（同时在打包 depends 声明）。
# 新增第三方系统依赖时先在 PR 里评估：能内嵌就内嵌，确需系统提供才加到这里。
readonly ALLOW_RE='^(ld-linux[^/]*\.so\..*|libc\.so\..*|libm\.so\..*|libpthread\.so\..*|libdl\.so\..*|librt\.so\..*|libresolv\.so\..*|libutil\.so\..*|libcrypt\.so\..*|libgcc_s\.so\..*|libstdc\+\+\.so\..*|libatomic\.so\..*|libgomp\.so\..*|libgtk-3\.so\..*|libgdk-3\.so\..*|libgdk_pixbuf-2\.0\.so\..*|libglib-2\.0\.so\..*|libgobject-2\.0\.so\..*|libgio-2\.0\.so\..*|libpango-1\.0\.so\..*|libpangocairo-1\.0\.so\..*|libcairo\.so\..*|libcairo-gobject\.so\..*|libharfbuzz\.so\..*|libatk-1\.0\.so\..*|libepoxy\.so\..*|libfontconfig\.so\..*|libfreetype\.so\..*|libz\.so\..*|libX11\.so\..*|libXext\.so\..*|libXi\.so\..*|libXfixes\.so\..*|libXrender\.so\..*|libxcb\.so\..*|libxkbcommon\.so\..*|libwayland-client\.so\..*|libwayland-cursor\.so\..*|libwayland-egl\.so\..*|libGL[^/]*\.so\..*|libEGL\.so\..*|libgbm\.so\..*|libdrm\.so\..*|libexpat\.so\..*|libpng16\.so\..*|libbrotli[^/]*\.so\..*|libgraphite2\.so\..*|libpixman-1\.so\..*|libthai\.so\..*|libdatrie\.so\..*|libfribidi\.so\..*|libffi\.so\..*|libpcre2-8\.so\..*|libuuid\.so\..*|libmount\.so\..*|libblkid\.so\..*|libselinux\.so\..*|libsystemd\.so\..*|libdbus-1\.so\..*|libcloudproviders\.so\..*|libsqlite3\.so\..*)$'

# 禁止项：OpenSSL 与 libcurl（scraper 的加密与 HTTP 均为内嵌 Rust 静态栈）。
readonly FORBID_RE='^(libssl|libcrypto|libcurl)\.so(\..*)?$'

usage() {
  sed -n '/^#  usage:/,/^#  exit codes:/p' "${BASH_SOURCE[0]}" | sed 's/^#  \{0,2\}//'
  exit 2
}

log() { echo "[linux] $*"; }
die() { echo "::error::$*" >&2; exit 1; }

require_tools() {
  missing=""
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
  done
  [ -z "$missing" ] || die "missing tools:$missing"
}

# ─────────────────────────── 参数 ───────────────────────────
step="${1:-}"
[ -n "$step" ] || usage
shift

bundle=""
appimage=""
control=""
allow_extra=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bundle)
      [ "$#" -ge 2 ] || usage
      bundle="$2"
      shift 2
      ;;
    --control)
      [ "$#" -ge 2 ] || usage
      control="$2"
      shift 2
      ;;
    --appimage)
      [ "$#" -ge 2 ] || usage
      appimage="$2"
      shift 2
      ;;
    --allow-extra)
      [ "$#" -ge 2 ] || usage
      allow_extra+=("$2")
      shift 2
      ;;
    -h | --help) usage ;;
    *) echo "unknown argument: $1" >&2 && usage ;;
  esac
done
[ -n "$bundle" ] || bundle="$BUNDLE_DEFAULT"

# ─────────────────────────── build ──────────────────────────
do_build() {
  log "build: native modules"
  bash "$ROOT/app/core/build-linux.sh"

  # 注意：这里**不得**加入任何测试（flutter test / cargo test / ctest）；
  # 测试只在本地执行，CI 只做编译与打包。
  log "build: flutter pub get / analyze / build linux"
  (
    cd "$ROOT/app"
    # --enforce-lockfile：lockfile 与 pubspec 不一致时**直接失败**，而不是静默
    # 重新解析依赖。历史上 CI 未设 PUB_HOSTED_URL（pub.dev），而开发者本机常设
    # 国内镜像，lockfile 里的 hosted URL 与 CI 不一致 → pub 忽略 lockfile 重新
    # 解析，把 nativeapi 升到 0.5.10（需要更新的 Dart），全平台构建一起红。
    flutter pub get --enforce-lockfile
    dart analyze lib
    # 发布通道：0=Release / 1=Beta / 2=Dev(默认) / 3=Nightly。
    # 未设置时不传 define，由应用内默认回退到 Dev；CI 按触发方式设置。
    channel_args=()
    if [ -n "${ARCHOERA_CHANNEL:-}" ]; then
      channel_args+=(--dart-define="ARCHOERA_CHANNEL=${ARCHOERA_CHANNEL}")
    fi
    # 构建时间：CI 手动派发 / Nightly 会注入，这里只透传；本地构建为空 → 不传。
    if [ -n "${ARCHOERA_BUILD_TIME:-}" ]; then
      channel_args+=(--dart-define="ARCHOERA_BUILD_TIME=${ARCHOERA_BUILD_TIME}")
    fi
    flutter build linux --release "${channel_args[@]}"
  )
}

# ────────────────────────── prepare ─────────────────────────
do_prepare() {
  require_tools patchelf readelf ldd file
  [ -d "$bundle" ] || die "bundle not found: $bundle"
  bundle="$(cd "$bundle" && pwd)"

  log "prepare: bundling self-contained runtime libraries + RUNPATH=\$ORIGIN"
  bash "$ROOT/app/core/bundle-linux-runtime.sh" "$bundle"

  log "prepare: LGPL license texts + aggregated notices"
  bash "$ROOT/app/core/bundle-licenses.sh" "$bundle"

  log "prepare: anti-tamper public key"
  cp "$ROOT/app/tool/watermark_pub.pem" "$bundle/ARCHOERA_PUBKEY.pem"

  # FFmpeg SONAME 实体化：CMake 只装版本号实体（libavcodec.so.63.24.100），
  # 而 DT_NEEDED 写的是 SONAME（libavcodec.so.63）。install 阶段写下的
  # ffmpeg-soname-links.txt（"<soname> <实体名>" 每行一条）在此转成同目录
  # 普通文件（拷贝实体），供加载器与完整性清单使用。幂等：已存在则跳过。
  if [ -f "$bundle/ffmpeg-soname-links.txt" ]; then
    while read -r soname real; do
      [ -n "$soname" ] || continue
      [ -f "$bundle/native/$real" ] || die "FFmpeg SONAME link target missing: $real"
      [ -f "$bundle/native/$soname" ] && continue
      cp -L "$bundle/native/$real" "$bundle/native/$soname"
      chmod 644 "$bundle/native/$soname"
    done < "$bundle/ffmpeg-soname-links.txt"
    rm -f "$bundle/ffmpeg-soname-links.txt"
  fi

  # native/ 下 FFmpeg 等库的符号链接指向同目录真实文件；tar/dpkg/AppImage 会
  # 保留链接，但若解包/搬运链丢了链接（或指向不存在的文件），加载器找不到库、
  # 完整性清单也缺项。这里直接把链接实体化（拷贝真实文件，不走链接），
  # 让每个被加载的名字都成为普通文件并计入清单。
  # 注意：必须在生成清单**之前**实体化（清单按内容哈希），否则链接名不在清单里。
  # 只处理 native/：Flutter 模板在 lib/ 下建的库符号链接（libflutter_linux_gtk.so
  # → libflutter_linux_gtk.so.1）必须保留，实体化会让 lib/ 体积翻倍。
  log "prepare: materializing native/ symlinks (keeping the original link names)"
  for link in "$bundle"/native/*; do
    [ -L "$link" ] || continue
    target="$(readlink -f "$link" 2>/dev/null || true)"
    [ -f "$target" ] || die "dangling native/ symlink: $(basename "$link")"
    rm -f "$link"
    cp -L "$target" "$link"
    chmod 644 "$link"
  done

  # 完整性清单（SEC-08）：必须在收拢/改写/实体化之后生成；旧的分离签名
  # 绑定旧清单，重生成前先清理（签名由 release 的 sign 阶段在打包前注入）。
  rm -f "$bundle/native/ARCHOERA-NATIVE-MANIFEST.sig1"
  sh "$ROOT/app/tool/gen_native_manifest.sh" "$bundle/native" "$bundle/archoera_mvsync"

  # 权限归一化（最小权限）：去组/其他写位。`cp -a` 会把构建机的 0666 权限带进
  # 包 → 同机其他用户可改写 FFI 库与清单。目录 0755、可执行 0755、普通文件 0644；
  # 符号链接不跟随（改链接目标的权限会误伤系统/工作区文件）。
  log "prepare: normalizing bundle file permissions"
  find "$bundle" -type d -exec chmod 755 {} + 2>/dev/null || true
  find "$bundle" -type f ! -perm -u+x -exec chmod 644 {} + 2>/dev/null || true
  find "$bundle" -type f -perm -u+x -exec chmod 755 {} + 2>/dev/null || true

  # 归一化会改变文件 ctime 但**不改内容**，清单摘要不受影响；此处不需重算。
}

# ─────────────────────────── guard ──────────────────────────
# 逐 ELF 校验依赖闭包。任何错误 → 非零退出。
do_guard() {
  require_tools readelf ldd
  [ -d "$bundle" ] || die "bundle not found: $bundle"
  bundle="$(cd "$bundle" && pwd)"
  native="$bundle/native"
  libdir="$bundle/lib"

  errors=0
  warnings=0
  report_system=()
  report_bundled=()

  fail() {
    echo "::error::$*" >&2
    errors=$((errors + 1))
  }
  warn() {
    echo "::warning::$*" >&2
    warnings=$((warnings + 1))
  }
  is_elf() { readelf -h "$1" >/dev/null 2>&1; }
  require_file() { [ -f "$1" ] || fail "required release file missing: ${1#"$bundle"/}"; }

  require_file "$bundle/archoera_mvsync"
  require_file "$native/archoera-audio-engine"
  require_file "$native/archoera-vault"
  require_file "$native/libarchoera_mediaengine.so"
  require_file "$native/libarchoera_scraper.so"
  require_file "$native/scanner-ffi.so"
  require_file "$native/indexer-ffi.so"
  require_file "$native/libe_sqlite3.so"
  [ -f "$native/libarchoera_kernel.so" ] \
    || warn "missing libarchoera_kernel.so (the engine falls back to FFmpeg/Stable)"

  # NativeAOT 的 dlopen 伴随库不在 DT_NEEDED 里，单独校验。
  for consumer in scanner-ffi.so indexer-ffi.so; do
    [ -f "$native/$consumer" ] || continue
    [ -f "$native/libe_sqlite3.so" ] \
      || fail "$consumer needs native/libe_sqlite3.so at runtime (dlopen, not in DT_NEEDED)"
  done

  elf_list="$(mktemp "${TMPDIR:-/tmp}/archoera-elf.XXXXXX")"
  trap 'rm -f "$elf_list"' EXIT
  find "$bundle" -maxdepth 3 -type f -print0 |
    while IFS= read -r -d '' f; do
      if is_elf "$f"; then
        printf '%s\n' "$f"
      fi
    done > "$elf_list"

  while IFS= read -r f; do
    [ -n "$f" ] || continue
    rel="${f#"$bundle"/}"

    # RUNPATH 只允许 $ORIGIN 相对路径（防构建机绝对路径进产物）
    while IFS= read -r rpath; do
      [ -n "$rpath" ] || continue
      old_ifs="$IFS"
      IFS=':'
      set -- $rpath
      IFS="$old_ifs"
      for p in "$@"; do
        [ -n "$p" ] || continue
        case "$p" in
          '$ORIGIN'*) ;;
          *) fail "$rel: RUNPATH contains a non-\$ORIGIN path: ${p} (prepare not run?)" ;;
        esac
      done
    done < <(readelf -d "$f" 2>/dev/null |
      sed -n 's/.*(\(RUNPATH\|RPATH\)).*\[\(.*\)\]/\2/p' || true)

    needed_list="$(mktemp "${TMPDIR:-/tmp}/archoera-needed.XXXXXX")"
    readelf -d "$f" 2>/dev/null |
      sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' > "$needed_list" || true
    if [ ! -s "$needed_list" ]; then
      rm -f "$needed_list"
      continue
    fi

    # 清掉构建环境继承的 LD_LIBRARY_PATH，让 ldd 完全按产物自身 RUNPATH 解析，
    # 「内嵌库存在但 RUNPATH 丢失」才会暴露，而不是被构建机路径掩盖。
    ldd_out="$(env -u LD_LIBRARY_PATH -u LD_PRELOAD ldd "$f" 2>&1 || true)"
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      fail "$rel: dependency cannot be resolved → $line"
    done < <(printf '%s\n' "$ldd_out" | grep 'not found' || true)

    while IFS= read -r n; do
      [ -n "$n" ] || continue

      if printf '%s' "$n" | grep -Eq "$FORBID_RE"; then
        fail "$rel: forbidden direct dependency ${n} (OpenSSL/libcurl must not be linked or loaded directly)"
        continue
      fi

      local_target=""
      for cand in "$(dirname "$f")/$n" "$native/$n" "$libdir/$n"; do
        if [ -e "$cand" ]; then
          local_target="$cand"
          break
        fi
      done
      resolved="$(printf '%s\n' "$ldd_out" |
        awk -v n="$n" '$1==n && $2=="=>" {print $3; exit}')"
      # 注意：不能写成 `[ ... ] && var=...`——set -e 下条件不成立会让整个
      # 脚本静默中止（bash 把该语句列表视为失败）。
      if [ "$resolved" = "not" ]; then
        resolved=""   # "=> not found" 已在上面报错
      fi
      if [ -z "$resolved" ]; then
        continue      # 同上，避免重复报错
      fi

      if [ -n "$local_target" ]; then
        case "$resolved" in
          "$bundle"/*) ;;
          *) fail "$rel: ${n} is bundled, but resolves to ${resolved:-<unresolved>} at runtime (\$ORIGIN not in effect?)" ;;
        esac
        soname="$(readelf -d "$local_target" 2>/dev/null |
          sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p' || true)"
        if [ -n "$soname" ] && [ "$soname" != "$n" ]; then
          fail "$rel: bundled $n has SONAME=${soname}, which does not match the requested name"
        fi
        report_bundled+=("$n -> ${local_target#"$bundle"/}")
        continue
      fi

      allowed=0
      if printf '%s' "$n" | grep -Eq "$ALLOW_RE"; then allowed=1; fi
      for pat in ${allow_extra[@]+"${allow_extra[@]}"}; do
        if [ "$n" = "$pat" ]; then
          allowed=1
        fi
      done
      if [ "$allowed" -eq 0 ]; then
        fail "$rel: unregistered system dependency ${n} (embed it when possible; add it to the allow list if the system must provide it)"
      else
        report_system+=("$n")
      fi
    done < "$needed_list"
    rm -f "$needed_list"
  done < "$elf_list"

  report="$bundle/ARCHOERA-DEPENDENCIES.txt"
  {
    echo "# ArchoeraMvsync release dependency manifest (generated, do not edit)"
    echo "# bundle: $(basename "$bundle")"
    echo
    echo "[system] provided by the distribution (package depends / bundled in AppImage)"
    printf '%s\n' ${report_system[@]+"${report_system[@]}"} | sort -u | sed '/^$/d'
    echo
    echo "[bundled] shipped inside the bundle (RUNPATH=\$ORIGIN)"
    printf '%s\n' ${report_bundled[@]+"${report_bundled[@]}"} | sort -u | sed '/^$/d'
    echo
    echo "[forbidden] direct dependency on libssl/libcrypto/libcurl: $([ "$errors" -eq 0 ] && echo none || echo 'see build log')"
  } > "$report"

  if [ "$errors" -gt 0 ]; then
    echo "dependency guard failed: $errors error(s), $warnings warning(s)" >&2
    exit 1
  fi
  log "dependency guard passed: $(printf '%s\n' ${report_system[@]+"${report_system[@]}"} | sort -u | sed '/^$/d' | wc -l) system libraries, " \
    "$(printf '%s\n' ${report_bundled[@]+"${report_bundled[@]}"} | sort -u | sed '/^$/d' | wc -l) bundled libraries"
}

# ───────────────────── deb 依赖声明校验 ─────────────────────
# dpkg/apt 不会替「只有 Provides 的虚拟包」自动挑提供者：Depends 若只写旧包名
# （如 Ubuntu 24.04 起的 libatk-bridge2.0-0 / libssl3 / libcurl4），用户端会报
# 「但是它是虚拟软件包」而安装失败。这里按构建机 apt 索引逐组校验：每个逗号
# 分组至少要有一个**真实存在**的备选包（跨发行版改名一律写 `新名 | 旧名`）。
do_deb_deps() {
  [ -n "$control" ] || usage
  [ -f "$control" ] || die "control file not found: $control"

  local depends_line errors=0 group alt group_ok group_alts
  depends_line="$(awk '/^Depends:/{sub(/^Depends:[ \t]*/, ""); print; exit}' "$control")"
  [ -n "$depends_line" ] || die "control is missing the Depends field: $control"

  # 非 Debian 系构建机（或容器里没有 apt 索引）无法判断包名，明确跳过而不是
  # 误报：该步骤在 Ubuntu CI 上必跑，正是发行版改名会踩到的地方。
  if ! command -v apt-cache >/dev/null 2>&1 || ! apt-cache show libc6 >/dev/null 2>&1; then
    log "deb-deps: no apt index available locally (not Debian-based or apt-get update not run), skipping the check"
    return 0
  fi

  local -a groups alts
  # 用 read -a 切分而不是嵌套管道/进程替换：嵌套 while read 会互相抢同一个 fd，
  # 后面的分组会被前面的内层循环读空。
  IFS=',' read -r -a groups <<< "$depends_line"
  for group in ${groups[@]+"${groups[@]}"}; do
    group_ok=0
    group_alts=""
    IFS='|' read -r -a alts <<< "$group"
    for alt in ${alts[@]+"${alts[@]}"}; do
      alt="$(printf '%s' "$alt" |
        sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]*\([^)]*\)$//; s/:(any|native)$//')"
      [ -n "$alt" ] || continue
      group_alts="${group_alts:+$group_alts | }$alt"
      if apt-cache show "$alt" >/dev/null 2>&1; then
        group_ok=1
      fi
    done
    [ -n "$group_alts" ] || continue
    if [ "$group_ok" -eq 0 ]; then
      echo "::error::deb Depends group contains no real package: $group_alts (dpkg refuses to install when only virtual packages provide it)" >&2
      errors=$((errors + 1))
    fi
  done

  [ "$errors" -eq 0 ] || \
    die "deb dependency declaration has ${errors} uninstallable group(s) (for the *t64 renames in Ubuntu 24.04+ write \"new name | old name\")"
  log "deb-deps: all ${#groups[@]} dependency groups are installable"
}

# ────────────────────────── 启动冒烟 ─────────────────────────
# Xvfb + 临时 HOME/XDG + LD_BIND_NOW 真实拉起发布包，存活 N 秒才算通过。
# smoke_run <可执行文件> [追加参数...]
smoke_run() {
  bin="$1"
  shift
  [ -x "$bin" ] || die "executable not found: $bin"
  require_tools timeout

  seconds="${ARCHOERA_SMOKE_SECONDS:-15}"
  case "$seconds" in
    '' | *[!0-9]*) die "ARCHOERA_SMOKE_SECONDS must be an integer" ;;
  esac
  [ "$seconds" -ge 3 ] || die "ARCHOERA_SMOKE_SECONDS must be >= 3"

  tmp="$(mktemp -d "${TMPDIR:-/tmp}/archoera-smoke.XXXXXX")"
  cleanup() { rm -rf "$tmp"; }
  trap cleanup EXIT
  mkdir -p "$tmp/home" "$tmp/data" "$tmp/config" "$tmp/cache" "$tmp/run"
  chmod 700 "$tmp/run"

  # 隔离用户数据：只测启动，不碰真实曲库/凭据/偏好
  export HOME="$tmp/home"
  export XDG_DATA_HOME="$tmp/data"
  export XDG_CONFIG_HOME="$tmp/config"
  export XDG_CACHE_HOME="$tmp/cache"
  export XDG_RUNTIME_DIR="$tmp/run"
  export GDK_BACKEND=x11
  export LIBGL_ALWAYS_SOFTWARE=1
  export NO_AT_BRIDGE=1
  # 启动阶段立即解析全部动态符号
  export LD_BIND_NOW=1
  # 构建环境可能为最小 FFmpeg 设了 LD_LIBRARY_PATH；冒烟必须模拟用户机
  unset LD_LIBRARY_PATH LD_PRELOAD

  launch=()
  if [ -z "${DISPLAY:-}" ]; then
    command -v xvfb-run >/dev/null 2>&1 \
      || die "no DISPLAY and xvfb-run is missing; install xvfb"
    launch=(xvfb-run -a -s "-screen 0 1280x800x24")
  fi
  if command -v dbus-run-session >/dev/null 2>&1; then
    launch=(dbus-run-session -- ${launch[@]+"${launch[@]}"})
  fi

  logf="$tmp/app.log"
  set +e
  timeout --signal=TERM --kill-after=5s "${seconds}s" \
    ${launch[@]+"${launch[@]}"} "$bin" "$@" > "$logf" 2>&1
  rc=$?
  set -e

  loader_re='error while loading shared libraries|cannot open shared object file|undefined symbol|symbol lookup error|GLIBCXX_[0-9.]+.*not found|GLIBC_[0-9.]+.*not found'
  if grep -Eq "$loader_re" "$logf"; then
    echo "startup smoke failed: dynamic load / symbol resolution error" >&2
    grep -E "$loader_re" "$logf" >&2 || true
    echo "--- app log (tail) ---" >&2
    tail -80 "$logf" >&2
    exit 1
  fi

  # timeout 主动结束（124）或 TERM 后仍存活被 KILL（137）都说明进入事件循环
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    log "startup smoke passed: $bin stayed running for ${seconds}s"
    return 0
  fi

  echo "startup smoke failed: process exited early (rc=${rc})" >&2
  echo "--- app log (tail) ---" >&2
  tail -80 "$logf" >&2
  exit 1
}

# ─────────────────────────── verify ─────────────────────────
do_verify() {
  do_guard

  [ -d "$bundle" ] || die "bundle not found: $bundle"
  bundle="$(cd "$bundle" && pwd)"
  native="$bundle/native"

  log "verify: key companion libraries are packaged and covered by the integrity manifest"
  for f in indexer-ffi.so scanner-ffi.so libe_sqlite3.so; do
    [ -f "$native/$f" ] || die "$f was not packaged into the Linux bundle"
  done
  grep -q 'indexer-ffi.so' "$native/ARCHOERA-NATIVE-MANIFEST.txt" \
    || die "integrity manifest is missing indexer-ffi.so"

  # SEC-08 清单必须存在且覆盖 native/ 下每个常规文件（含实体化后的 FFmpeg 链接名）。
  # 缺清单会让运行期整包退回「开发态跳过校验」——发布包不能接受这种降级。
  manifest="$native/ARCHOERA-NATIVE-MANIFEST.txt"
  [ -f "$manifest" ] || die "integrity manifest missing: native/ARCHOERA-NATIVE-MANIFEST.txt"
  for f in "$native"/*; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    [ "$base" = "ARCHOERA-NATIVE-MANIFEST.txt" ] && continue
    [ "$base" = "ARCHOERA-NATIVE-MANIFEST.sig1" ] && continue
    case "$base" in ARCHOERA-NATIVE-MANIFEST.txt.tmp.*) continue ;; esac
    grep -q "  ${base}\$" "$manifest" || die "integrity manifest is missing ${base}"
  done

  # 文件权限守卫（最小权限）：bundle 内文件不得带组/其他用户写权限
  # （`cp -a` 把构建机的 0666 权限带进包 → 同机其他用户可改写 FFI 库）。
  # 目录保持 0755（需可穿越），普通文件应 0644/0755。
  log "verify: file permission guard (group/other write bits)"
  bad_perm="$(find "$bundle" -type f -perm /022 -print | head -20 || true)"
  if [ -n "$bad_perm" ]; then
    echo "::error::these bundle files are writable by group/others:" >&2
    printf '%s\n' "$bad_perm" >&2
    die "fix the bundle file permissions (expected 0644 or 0755) and rerun prepare"
  fi

  smoke_run "$bundle/archoera_mvsync"
}

# ──────────────────────────── 分发 ──────────────────────────
case "$step" in
  build) do_build ;;
  prepare) do_prepare ;;
  guard) do_guard ;;
  deb-deps) do_deb_deps ;;
  verify) do_verify ;;
  smoke-appimage)
    [ -n "$appimage" ] || usage
    [ -f "$appimage" ] || die "AppImage not found: $appimage"
    require_tools timeout
    log "smoke: AppImage（--appimage-extract-and-run）"
    smoke_run "$(cd "$(dirname "$appimage")" && pwd)/$(basename "$appimage")" \
      --appimage-extract-and-run
    ;;
  all)
    # 显式串行（不能用 `a; b; c` 分号序列：退出码会被最后一条命令覆盖）
    if [ "${SKIP_BUILD:-0}" = "1" ]; then
      log "SKIP_BUILD=1, skipping the build"
    else
      do_build
    fi
    do_prepare
    do_verify
    ;;
  *) usage ;;
esac
