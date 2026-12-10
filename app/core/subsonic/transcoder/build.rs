// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Windows VERSIONINFO 注入（仅 Windows 宿主 + Windows 目标）。
//! `archoera_transcoder.dll` 由 Subsonic 服务按需加载；补全元数据与版本号，
//! 版本来源与主程序一致（`app/pubspec.yaml`）。字段设置与版本解析在
//! `../../shared/rust/version_resource.rs`，非 Windows 构建直接跳过。

use std::env;
use std::path::Path;

include!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../shared/rust/version_resource.rs"
));

fn main() {
    // `include!` 进来的共享片段不被 cargo 跟踪，需显式声明（含非 Windows 宿主）。
    println!("cargo:rerun-if-changed=../../shared/rust/version_resource.rs");

    let manifest_dir = env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR");
    version_resource::emit(
        Path::new(&manifest_dir),
        version_resource::Info {
            pubspec_rel: "../../../pubspec.yaml",
            icon_rel: "../../../windows/runner/resources/app_icon.ico",
            description: "ArchoeraMvsync Subsonic transcoder",
            internal_name: "archoera_transcoder",
            original_filename: "archoera_transcoder.dll",
            filetype: Some(2), // VFT_DLL
        },
    );
}
