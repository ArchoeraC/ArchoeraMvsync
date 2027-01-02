#!/usr/bin/env bash
# ArchoeraMvsync Flatpak packaging ("wrap a prebuilt bundle"; no flatpak-builder build from source).
#
# usage:
#   package-flatpak.sh <bundle> <version>
# artifact: dist/linux/ArchoeraMvsync-v<version>-flatpak-x86_64.flatpak
#
# requires: flatpak installed and the flathub remote configured (the script installs the Platform runtime).
# note: the whole bundle goes into /app (files/) to keep the relative paths used by FFI and the
#       engine subprocess; /app/bin/archoera_mvsync is a wrapper, the real entry is /app/archoera_mvsync.
set -euo pipefail

APP_NAME="ArchoeraMvsync"
APP_ID="awa.archoera.betastudio2.archoera_mvsync"
BIN="archoera_mvsync"
RUNTIME="org.freedesktop.Platform//24.08"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DIST="$ROOT/dist/linux"
WORK="$HERE/work"

bundle="${1:-}"; version="${2:-}"
if [[ -z "$bundle" || -z "$version" ]]; then
  echo "usage: package-flatpak.sh <bundle path> <version>" >&2
  exit 2
fi
bundle="$(cd "$bundle" && pwd)"

appdir="$WORK/flatpak-app"
repo="$WORK/flatpak-repo"
mkdir -p "$DIST" "$WORK"
rm -rf "$appdir" "$repo"

flatpak --user remote-add --if-not-exists flathub \
  https://flathub.org/repo/flathub.flatpakrepo
flatpak --user install -y --noninteractive "$RUNTIME"

# 1) init：SDK 与 Runtime 都指向 Platform（本方式不编译，无需完整 SDK）。
#    注：build-* 系列命令只操作本地目录，不接受 --user（报 Unknown option）。
flatpak build-init "$appdir" "$APP_ID" "$RUNTIME" "$RUNTIME"

# 2) 放入 bundle（/app 根布局与 tar.gz 完全一致）
cp -a "$bundle/." "$appdir/files/"

# 3) 包装脚本 + 桌面条目 + metainfo + 图标
mkdir -p "$appdir/files/bin" \
  "$appdir/files/share/applications" \
  "$appdir/files/share/metainfo"
cat > "$appdir/files/bin/$BIN" <<EOF
#!/bin/sh
exec /app/$BIN "\$@"
EOF
chmod +x "$appdir/files/bin/$BIN"
sed "s|@EXEC@|/app/bin/$BIN %U|g" "$HERE/archoera-mvsync.desktop.in" \
  > "$appdir/files/share/applications/$APP_ID.desktop"
sed "s|@VERSION@|$version|g" \
  "$HERE/awa.archoera.betastudio2.archoera_mvsync.metainfo.xml.in" \
  > "$appdir/files/share/metainfo/$APP_ID.metainfo.xml"
for size in 32 48 64 128 256 512; do
  icon="$ROOT/app/linux/runner/resources/app_icon_${size}.png"
  [[ -f "$icon" ]] || continue
  install -Dm644 "$icon" \
    "$appdir/files/share/icons/hicolor/${size}x${size}/apps/$APP_ID.png"
done

# 4) finish：网络（媒体服务）、音频、图形（X11/Wayland/DRI）、home（本地曲库）、
#    系统托盘（StatusNotifierItem over D-Bus：以对象路径形式向 Watcher 注册，
#    由面板按调用者唯一连接名定位，无需 --own-name=org.kde.*）
#    音频：只授权 pulseaudio socket。原生 PipeWire 后端在沙箱内连接失败会自动
#    回退 PulseAudio（宿主 pipewire-pulse 仍走 PipeWire），故无需 pipewire socket
#    （旧 Flatpak 也不支持该 socket，避免 build-finish 失败）。
flatpak build-finish \
  --command=$BIN \
  --share=ipc --share=network \
  --socket=x11 --socket=wayland --socket=pulseaudio \
  --device=dri --filesystem=home \
  --talk-name=org.kde.StatusNotifierWatcher \
  "$appdir"

# 5) 导出 + 打包为单文件 .flatpak
flatpak build-export --no-update-summary "$repo" "$appdir"
flatpak build-bundle "$repo" \
  "$DIST/$APP_NAME-v$version-flatpak-x86_64.flatpak" "$APP_ID"
echo "→ $DIST/$APP_NAME-v$version-flatpak-x86_64.flatpak"
