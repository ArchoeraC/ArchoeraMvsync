# FFI 动态库布局整理规划（归档）

> 状态：**已实施（2026-08-12，三步全部完成）**。定位：消除自研工具链 FFI 动态库在 bundle 中的「散装」分布——统一
> 集中到单一目录，合并 Dart 侧 5 套路径解析逻辑，降低构建产物与打包链路的杂乱度。

## 1. 原问题

- bundle 内各库各占一个 `<module>/build/` 子目录（audio-engine / scanner / scraper / subsonic），downloader 更是
  Cargo 的 `target/{debug,release}` 双份；平台 CMake 用 `install(... OPTIONAL)` 把构建目录原样搬进 bundle，杂乱由
  构建侧一路传导到产物，安装包/调试定位困难，且 release 包会携带 debug 产物。
- Dart 侧 **5 套独立路径解析**（按文件名 + 系统搜索路径、`exe` 祖先链、环境变量覆盖各自实现），改一处易漏其他。

## 2. 目标形态

- **全部 FFI 库平铺到 `bundle/native/`**（Windows `.dll` / macOS `.dylib`，命名沿用各模块约定），避免与 Flutter
  标准 `lib/`、`data/` 混排。
- **合并为统一工具 `NativeLibPaths`**（`app/lib/services/native_lib_paths.dart`，`NativeModule` 枚举承载平台
  文件名 / 环境变量 / 候选路径），所有模块共用一套「环境变量覆盖 → bundle 祖先链 → dev 兜底」逻辑；保留既有
  `ARCHOERA_AUDIO_ENGINE` / `ARCHOERA_SCANNER_FFI` / `ARCHOERA_DOWNLOADER_SO` 兼容，新增统一
  `ARCHOERA_NATIVE_DIR`。
- 构建侧只统一「安装进 bundle」的目标位置（install `DESTINATION native/`），**各模块构建输出目录保持现状**，
  不动各模块 CMake 工程；downloader 由 CI/打包脚本从 `target/release/` 复制进 `native/`（仅 release）。

## 3. 结果与偏差

7 个加载点（engine_bindings / fft_bindings / scanner_ffi / scraper_bindings / subsonic_bindings /
downloader_ffi + scanner 的 sqlite 同目录预加载）全部改走 `NativeLibPaths`；`NativeModule.candidates` 含
`native`（优先）与旧 `<module>/build`（dev 回退，无害）。Linux `bundle/native/` 平铺 10 产物（8 库 +
`archoera-audio-engine` + `archoera-vault`），bundle 顶层已无旧模块目录；播放/FFT/扫描入库/刮削/Subsonic/下载
功能回归通过，环境变量覆盖行为不回退。

偏差：路径解析统一返回**绝对路径**再 open；mingw 运行库与 vcpkg FFmpeg DLL 装到 **exe 根目录**（Windows 按 exe
目录解析依赖）；macOS 无 CMake install 层，在 `build-macos.yml` 的 `flutter build` 后拷入 `.app/Contents/native/`，
且 Homebrew 依赖 install_name 为绝对路径、真机需 Homebrew 环境；transcoder 路径注入留待服务端生命周期接入。

## 4. 风险与已落地缓解

- **加载顺序劫持（SEC-08，威胁等级 L2）**：本库虽按绝对路径加载，但**传递依赖**（FFmpeg / 转码器 / libc）仍走
  动态链接器搜索路径（`LD_LIBRARY_PATH` / `DT_RPATH` / DLL 搜索顺序 / `DYLD_*`），且 dev 兜底与 env 指向的目录
  可写时可被同用户替换。**已落地（2026-10-12）**：产物统一「绝对路径再 open」；构建期对 bundled `native/` 全部
  文件（FFI 库、vault、主程序、AOT `libapp.so`）生成 SHA-256 清单，运行期在 `open` 前按 basename 校验（打包态
  fail-closed、开发态跳过；清单只锚定 exe/cwd），实现见 `app/lib/services/native_integrity.dart` +
  `app/tool/gen_native_manifest.sh`，生成时机在二进制后处理之后（Linux patchelf 之后、macOS `dylibbundler`/
  `codesign` 之后、Windows CMake install）。**残余**：主程序自身进程内无法自证、原生传递依赖的 `dlopen` 不由
  Dart 拦截（见 security-review SEC-08）。
