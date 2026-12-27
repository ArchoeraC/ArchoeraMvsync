# vendor/mp3lame-sys

上游：[`mp3lame-sys`](https://crates.io/crates/mp3lame-sys) 0.2.1（LGPL-3.0），
`mp3lame-encoder` 0.3.0 的传递依赖，负责把 LAME 4.1 源码编译成静态库并链接。

## 为什么 vendored

macOS x86_64 上 `lame/libmp3lame/util.c` 的 `has_SSE2/has_AVX2/has_AVX512` 走
`__builtin_cpu_supports()`，clang 会把它降级成对隐藏符号 `__cpu_model` 的引用；
该符号由 `libclang_rt.builtins`（或 GCC 的 libgcc）提供，而 Rust 以
`-nodefaultlibs` 链接 cdylib，最终报：

```
Undefined symbols for architecture x86_64:
  "___cpu_model", referenced from:
      _has_AVX2 in libmp3lame_sys-*.rlib(util.o)
```

上游 0.2.1（LAME 4.1 首次引入这套运行时探测）尚未修复。

因此把 crate 复制到本目录，仅做**最小改动**：

1. `lame/libmp3lame/util.c`：在 `__clang__ && __APPLE__` 的 x86 目标上不再使用
   `__builtin_cpu_supports()`，改走与 MSVC 分支同逻辑的内联 CPUID / XGETBV 探测
   （新增 `LAME_CPUID_CLANG` 分支与 `lame_xgetbv0()`）；
2. `Cargo.toml`（本模块根目录）用 `[patch.crates-io] mp3lame-sys = { path = ... }`
   强制使用本目录。

其余源码（含 LAME 4.1 与 `build.rs`）与上游 0.2.1 一致；Linux / Windows 构建
仍走 `__builtin_cpu_supports()`（或 MSVC CPUID），行为不变。

升级 `mp3lame-encoder` / `mp3lame-sys` 时重新拉取 crate、重放上述改动，并跑
`cargo build --release`（macOS x86_64 需真机/CI 验证链接）后再提交。
