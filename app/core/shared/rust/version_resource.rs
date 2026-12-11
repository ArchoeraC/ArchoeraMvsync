// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 各 crate `build.rs` 共享的 Windows VERSIONINFO 注入片段：`include!` 展开到 build
// 脚本的 crate 根（模块名 `version_resource`），层级不同时自行调整 `..` 段数；
// 调用方负责 `cargo:rerun-if-changed=<relative>/shared/rust/version_resource.rs`。
//
// 版本号统一取自 `app/pubspec.yaml`（与主程序一致），路径由调用方按 crate 根给出。
// 只有「Windows 宿主 + Windows 目标」才调用 `rc.exe`：Linux/macOS 交叉编译没有可用的
// Windows SDK 资源编译器，提前返回不影响测试与链接；`winres` 是各 crate 的无条件
// build-dependency，所以共享代码在非 Windows 宿主上同样参与类型检查。

mod version_resource {
    //! Windows 版本资源（VERSIONINFO + 图标）的共享实现。
    //!
    //! 公司 / 版权 / 产品名 / 仓库链接 / 语言等字段对所有产物一致，固定在共享
    //! 代码里；与 crate 相关的字段由 [`Info`] 传入。

    use std::env;
    use std::fs;
    use std::path::Path;

    /// 各 crate 的 VERSIONINFO 差异项。
    pub(crate) struct Info<'a> {
        /// `pubspec.yaml` 相对 crate 根的路径，同时用作 `cargo:rerun-if-changed`。
        pub(crate) pubspec_rel: &'a str,
        /// 主程序图标相对 crate 根的路径；文件不存在则跳过图标。
        pub(crate) icon_rel: &'a str,
        /// VERSIONINFO `FileDescription`。
        pub(crate) description: &'a str,
        /// VERSIONINFO `InternalName`，也用于编译失败信息。
        pub(crate) internal_name: &'a str,
        /// VERSIONINFO `OriginalFilename`。
        pub(crate) original_filename: &'a str,
        /// VERSIONINFO `FILETYPE`（`u64` 对齐 winres API）：DLL 传 `Some(2)`
        /// （VFT_DLL）；exe 传 `None`，沿用 winres 的默认值 VFT_APP。
        pub(crate) filetype: Option<u64>,
    }

    /// 按差异项生成并编译 Windows 资源；非 Windows 宿主 / 目标直接返回。
    pub(crate) fn emit(manifest_dir: &Path, info: Info<'_>) {
        let host = env::var("HOST").unwrap_or_default();
        if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") || !host.contains("windows")
        {
            return;
        }

        let (version, packed) = app_version(&manifest_dir.join(info.pubspec_rel));

        let mut res = winres::WindowsResource::new();
        res.set("CompanyName", "io.awa.archoera.betastudio2")
            .set("FileDescription", info.description)
            .set("InternalName", info.internal_name)
            .set(
                "LegalCopyright",
                "Copyright (C) 2026 io.awa.archoera.betastudio2",
            )
            .set("OriginalFilename", info.original_filename)
            .set("ProductName", "ArchoeraMvsync")
            .set("Comments", "https://github.com/ArchoeraC/ArchoeraMvsync")
            .set("FileVersion", &version)
            .set("ProductVersion", &version)
            .set_version_info(winres::VersionInfo::FILEVERSION, packed)
            .set_version_info(winres::VersionInfo::PRODUCTVERSION, packed)
            .set_language(0x0409); // en-US
        if let Some(filetype) = info.filetype {
            res.set_version_info(winres::VersionInfo::FILETYPE, filetype);
        }

        let icon = manifest_dir.join(info.icon_rel);
        if icon.exists() {
            res.set_icon(&icon.to_string_lossy());
        }

        res.compile().unwrap_or_else(|err| {
            panic!("compile {} Windows resources: {err}", info.internal_name)
        });
        println!("cargo:rerun-if-changed={}", info.pubspec_rel);
    }

    /// 返回（原始版本串，四段式打包值）。
    /// `1.0.2+7` → (`1.0.2+7`, 0x0001_0000_0002_0007)。
    fn app_version(pubspec: &Path) -> (String, u64) {
        let raw = fs::read_to_string(pubspec)
            .ok()
            .and_then(|text| {
                text.lines()
                    .find_map(|line| line.trim().strip_prefix("version:"))
                    .map(str::trim)
                    .filter(|v| !v.is_empty())
                    .map(str::to_owned)
            })
            .unwrap_or_else(|| "0.0.0".to_string());

        let mut numeric = raw.split('+');
        let base = numeric.next().unwrap_or("0.0.0");
        let build = numeric
            .next()
            .and_then(|b| b.parse::<u64>().ok())
            .unwrap_or(0)
            .min(0xffff);

        let mut parts = base.split('.').map(|p| p.parse::<u64>().unwrap_or(0));
        let major = parts.next().unwrap_or(0).min(0xffff);
        let minor = parts.next().unwrap_or(0).min(0xffff);
        let patch = parts.next().unwrap_or(0).min(0xffff);
        let packed = (major << 48) | (minor << 32) | (patch << 16) | build;

        (raw, packed)
    }
}
