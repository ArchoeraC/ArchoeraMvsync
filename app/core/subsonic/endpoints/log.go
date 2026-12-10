// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

package endpoints

// 统一日志助手（见 docs/unified-logging.md §4）：tag 提供模块标签，由统一
// sink 渲染为 `[HH:mm:ss LEVEL] [subsonic] …`。禁止直接使用标准库 log.*。
// 直接复用 logging 包的实现，避免各包重复四层包装。
import "github.com/betastudio2/archoera-subsonic/logging"

var (
	logDebug = logging.Debug
	logInfo  = logging.Info
	logWarn  = logging.Warn
	logError = logging.Error
)
