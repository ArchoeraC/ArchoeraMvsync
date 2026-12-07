#include "my_application.h"

#include <cstdio>
#include <cstring>
#include <string>

// 原生 `archoerashell` 入口（Rust staticlib，见 app/core/shell）。
// 在 GTK/Flutter 初始化之前拦截子命令：命令行调用完全不加载 Flutter 引擎。
extern "C" int archoera_shell_main(int argc, char** argv);

static bool has_shell_subcommand(int argc, char** argv) {
  for (int i = 1; i < argc; i++) {
    if (std::strcmp(argv[i], "archoerashell") == 0) return true;
  }
  return false;
}

// 「以 X11 启动」偏好文件：`<数据目录>/linux-backend`，内容 `x11` 表示下次
// 启动走 XWayland。路径推导必须与 Dart 侧
// `lib/services/platform/linux_backend.dart`（`resolveDataDir()`）一致：
// 优先 `ARCHOERA_DATA_DIR`，否则 `$HOME/.local/share/ArchoeraMvsync`。
static std::string backend_preference_file() {
  const char* override_dir = g_getenv("ARCHOERA_DATA_DIR");
  if (override_dir != nullptr && override_dir[0] != '\0') {
    return std::string(override_dir) + "/linux-backend";
  }
  const char* home = g_get_home_dir();
  if (home == nullptr) return std::string();
  return std::string(home) + "/.local/share/ArchoeraMvsync/linux-backend";
}

static bool x11_preference_enabled() {
  const std::string path = backend_preference_file();
  if (path.empty()) return false;
  gchar* contents = nullptr;
  gsize length = 0;
  if (!g_file_get_contents(path.c_str(), &contents, &length, nullptr)) {
    return false;  // 文件缺失 / 不可读：按自动处理
  }
  g_strchomp(contents);  // 去掉尾部换行/空白
  const bool want_x11 = g_ascii_strcasecmp(contents, "x11") == 0;
  g_free(contents);
  return want_x11;
}

// 显示后端选择（Linux）：只改 GDK 后端，必须在 GTK/GDK 初始化之前生效，
// 因此放在 main() 最前段。
//
// 优先级（高 → 低）：
//   1. 命令行 `--x11` / `--wayland`（排障/脚本用，最高优先）
//   2. 应用内设置「以 X11 启动」（标记文件；用户对本应用的显式选择）
//   3. 环境变量 `GDK_BACKEND`（保持用户/打包器既有行为）
//
// 安全阀：标记文件要求 `DISPLAY` 存在才生效——会话里没有 XWayland 时
// 强上 X11 会让应用直接起不来，而用户此时又进不了设置页去关掉它。
//
// 处理完把这两个参数从 argv 摘掉，避免作为 Dart 入口参数下发
// （Dart 侧只解析深链与已知开关）。
static void apply_backend_flag(int* argc, char** argv) {
  const char* backend = nullptr;
  int dst = 1;
  for (int i = 1; i < *argc; i++) {
    if (std::strcmp(argv[i], "--x11") == 0) {
      backend = "x11";
      continue;
    }
    if (std::strcmp(argv[i], "--wayland") == 0) {
      backend = "wayland";
      continue;
    }
    argv[dst++] = argv[i];
  }
  argv[dst] = nullptr;
  *argc = dst;

  const char* source = "命令行";
  if (backend == nullptr && x11_preference_enabled()) {
    const char* display = g_getenv("DISPLAY");
    if (display != nullptr && display[0] != '\0') {
      backend = "x11";
      source = "设置项";
    } else {
      std::fprintf(stderr,
                   "[launch] 已选择「以 X11 启动」但 DISPLAY 未设置，"
                   "本次回退自动后端\n");
    }
  }
  if (backend == nullptr) return;  // 未显式指定：交给环境变量 / GDK 默认
  g_setenv("GDK_BACKEND", backend, TRUE);
  // 启动后端落 stderr：桌面条目启动时 stdout/stderr 通常丢到 /dev/null，
  // 但终端/开发场景能直接看到，崩溃报告里的环境也能对上。
  std::fprintf(stderr, "[launch] GDK_BACKEND=%s（%s指定）\n", backend, source);
}

int main(int argc, char** argv) {
  if (has_shell_subcommand(argc, argv)) {
    return archoera_shell_main(argc, argv);
  }
  apply_backend_flag(&argc, argv);
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}