// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Windows VERSIONINFO 注入（仅 Windows 目标；其它平台直接跳过）。
//!
//! `archoera-vault.exe` 以前是完全没有版本资源的裸 exe：未签名 + 无元数据 +
//! DPAPI/进程查询导入，极易被 AV 的启发式打高分。这里从 `app/pubspec.yaml`
//! 读取应用版本，写入 FileVersion/ProductVersion 与公司/产品字段，并复用主程序
//! 图标；不改变任何运行期行为。字段设置与版本解析在
//! `../../shared/rust/version_resource.rs`。

use std::env;
use std::path::Path;

include!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../shared/rust/version_resource.rs"
));

fn main() {
    // `include!` 进来的共享片段不被 cargo 跟踪，需显式声明（含非 Windows 宿主）。
    println!("cargo:rerun-if-changed=../shared/rust/version_resource.rs");

    // 共享实现只在「Windows 宿主 + Windows 目标」时调用 rc.exe：Linux/macOS 交叉
    // 编译（vault-rs/test-windows.sh 的 msvc-wine、cross-macos.sh）没有可用的
    // Windows SDK 资源编译器；跳过版本资源不影响测试与链接。
    let manifest_dir = env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR");
    version_resource::emit(
        Path::new(&manifest_dir),
        version_resource::Info {
            pubspec_rel: "../../pubspec.yaml",
            icon_rel: "../../windows/runner/resources/app_icon.ico",
            description: "ArchoeraMvsync credential vault",
            internal_name: "archoera-vault",
            original_filename: "archoera-vault.exe",
            filetype: None, // winres 默认 VFT_APP
        },
    );
}
