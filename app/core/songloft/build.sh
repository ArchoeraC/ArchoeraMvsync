#!/usr/bin/env bash
# 构建 Archoera Songloft 客户端 Go FFI 库（libarchoera_songloft.{so,dylib,dll}）
# 三端通用：Linux .so / macOS .dylib / Windows(Git Bash) .dll
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$ROOT/build"

case "$(uname -s)" in
  Darwin*) EXT="dylib" ;;
  MINGW*|MSYS*|CYGWIN*) EXT="dll" ;;
  *) EXT="so" ;;
esac

echo "[songloft] building client FFI library (go c-shared)..."
(cd "$ROOT" && CGO_ENABLED=1 go build -buildmode=c-shared -o "build/libarchoera_songloft.$EXT" .)

echo "[songloft] symbol check:"
# `nm -g`（外部符号）三端通用；`-D` 是 GNU 专有，macOS 的 nm 会报
# "File format has no dynamic symbol table"（虽不影响构建，但会污染 CI 日志）。
nm -g "$ROOT/build/libarchoera_songloft.$EXT" | grep -E 'archoera_songloft' || true
echo "[songloft] build ok"
