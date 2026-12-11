// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

package endpoints

// 转码器动态库的公共 Go 层封装：openTranscoder / closeTranscoder /
// callTranscode。平台差异（dlopen/dlsym 与 LoadLibrary/GetProcAddress）只保留
// 在 transcoder_unix.go / transcoder_windows.go 的窄桥接里。

/*
#include <stdlib.h>
*/
import "C"

import (
	"unsafe"

	"github.com/betastudio2/archoera-subsonic/logging"
)

// openTranscoder 打开转码器动态库，失败返回 nil
func openTranscoder(path string) unsafe.Pointer {
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	h := transcoderOpenNative(unsafe.Pointer(cPath))
	if h != nil {
		// 统一日志：把本进程 Go 侧保存的 sink 指针转发给转码器
		//（转码器在同进程内运行，可直接回调 archoera_log_write）。
		transcoderApplyLogSinkNative(h, logging.SinkPtr(), logging.MinLevel())
	}
	return h
}

// closeTranscoder 关闭转码器句柄
func closeTranscoder(h unsafe.Pointer) {
	if h != nil {
		transcoderCloseNative(h)
	}
}

// callTranscode 调用 archoera_transcode_mp3；返回 0 表示成功
func callTranscode(h unsafe.Pointer, inPath, outPath string, bitrate, sampleRate, channels, skip int) int {
	cIn := C.CString(inPath)
	defer C.free(unsafe.Pointer(cIn))
	cOut := C.CString(outPath)
	defer C.free(unsafe.Pointer(cOut))
	return transcoderCallNative(h, unsafe.Pointer(cIn), unsafe.Pointer(cOut),
		bitrate, sampleRate, channels, skip)
}
