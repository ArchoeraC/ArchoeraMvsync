// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//go:build !windows

package endpoints

// 转码器动态库加载（非 Windows 平台：dlopen/dlsym）。公共 Go 层封装见
// transcoder.go，本文件只保留平台分支的 C 侧解析与窄桥接。
//
// Windows 版见 transcoder_windows.go（LoadLibrary/GetProcAddress）。

/*
#cgo LDFLAGS: -ldl
#include <dlfcn.h>
#include <stdlib.h>
typedef int (*archoera_transcode_fn)(const char*, const char*, int, int, int, int);
typedef void (*archoera_set_log_sink_fn)(void*, int);
static void* archoera_dlopen(const char* path) { return dlopen(path, RTLD_NOW); }
static int archoera_dlclose(void* h) { return dlclose(h); }
static int archoera_call_transcode(void* h, const char* in, const char* out, int br, int sr, int ch, int skip) {
    archoera_transcode_fn fn = (archoera_transcode_fn)dlsym(h, "archoera_transcode_mp3");
    if (!fn) return -100;
    return fn(in, out, br, sr, ch, skip);
}
// 解析并转发统一日志 sink（转码器符号缺失时返回 -100，静默跳过）。
static int archoera_apply_log_sink(void* h, void* sink, int min) {
    archoera_set_log_sink_fn fn = (archoera_set_log_sink_fn)dlsym(h, "archoera_transcoder_set_log_sink");
    if (!fn) return -100;
    fn(sink, min);
    return 0;
}
*/
import "C"

import "unsafe"

// transcoderOpenNative 用 dlopen 打开库，路径由 Go 侧 C.CString 提供。
func transcoderOpenNative(cPath unsafe.Pointer) unsafe.Pointer {
	return C.archoera_dlopen((*C.char)(cPath))
}

// transcoderCloseNative 用 dlclose 关闭句柄。
func transcoderCloseNative(h unsafe.Pointer) { C.archoera_dlclose(h) }

// transcoderApplyLogSinkNative 把统一日志 sink 与最小级别转发给转码器。
func transcoderApplyLogSinkNative(h, sink unsafe.Pointer, minLevel int) {
	C.archoera_apply_log_sink(h, sink, C.int(minLevel))
}

// transcoderCallNative 调用 archoera_transcode_mp3。
func transcoderCallNative(h, cIn, cOut unsafe.Pointer, bitrate, sampleRate, channels, skip int) int {
	return int(C.archoera_call_transcode(h, (*C.char)(cIn), (*C.char)(cOut),
		C.int(bitrate), C.int(sampleRate), C.int(channels), C.int(skip)))
}
