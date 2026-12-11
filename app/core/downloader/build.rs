// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Windows VERSIONINFO 注入（仅 Windows 宿主 + Windows 目标）。
//!
//! `archoera_downloader.dll` 是 Dart FFI 直载的 cdylib；补全制作者/产品/版本/原始
//! 文件名等元数据，避免未签名 + 无版本资源的裸 DLL 被 AV 启发式打高分。
//! 与版本无关的公共字段与版本解析走 `../../shared/rust/version_resource.rs`
//! 共享实现，版本号从 `app/pubspec.yaml` 读取，与主程序保持一致。

use std::env;
use std::path::Path;

include!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../shared/rust/version_resource.rs"
));

fn main() {
    // `include!` 进来的共享片段不被 cargo 跟踪，需显式声明（含非 Windows 宿主）。
    println!("cargo:rerun-if-changed=../shared/rust/version_resource.rs");

    let manifest_dir = env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR");
    version_resource::emit(
        Path::new(&manifest_dir),
        version_resource::Info {
            pubspec_rel: "../../pubspec.yaml",
            icon_rel: "../../windows/runner/resources/app_icon.ico",
            description: "ArchoeraMvsync download engine",
            internal_name: "archoera_downloader",
            original_filename: "archoera_downloader.dll",
            filetype: Some(2), // VFT_DLL
        },
    );
}
