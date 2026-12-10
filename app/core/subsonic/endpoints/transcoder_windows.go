// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//go:build windows

package endpoints

// 转码器动态库加载（Windows：LoadLibrary/GetProcAddress）。公共 Go 层封装见
// transcoder.go，本文件只保留平台分支的 C 侧解析与窄桥接。
//
// 注意：Windows 上服务端 DLL（mingw 构建）与转码器 DLL（Rust MSVC cdylib）
// 通过系统 ABI 互操作，句柄为 HMODULE。

/*
#include <windows.h>
#include <stdlib.h>
typedef int (*archoera_transcode_fn)(const char*, const char*, int, int, int, int);
typedef void (*archoera_set_log_sink_fn)(void*, int);
// path 为 UTF-8 字节（Go C.CString）。LoadLibraryA 按 ANSI 代码页解释，非 ASCII
// 目录（如 AppData 中文用户名下）会加载失败 → 转 UTF-16 用 LoadLibraryW。
static void* archoera_dlopen(const char* path) {
    wchar_t* wpath;
    void* h;
    int n;
    if (!path) return NULL;
    n = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    if (n <= 0) return NULL;
    wpath = (wchar_t*)malloc((size_t)n * sizeof(wchar_t));
    if (!wpath) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, n);
    h = (void*)LoadLibraryW(wpath);
    free(wpath);
    return h;
}
static int archoera_dlclose(void* h) { return FreeLibrary((HMODULE)h) ? 0 : -1; }
static int archoera_call_transcode(void* h, const char* in, const char* out, int br, int sr, int ch, int skip) {
    archoera_transcode_fn fn = (archoera_transcode_fn)(void*)GetProcAddress((HMODULE)h, "archoera_transcode_mp3");
    if (!fn) return -100;
    return fn(in, out, br, sr, ch, skip);
}
// 解析并转发统一日志 sink（转码器符号缺失时返回 -100，静默跳过）。
static int archoera_apply_log_sink(void* h, void* sink, int min) {
    archoera_set_log_sink_fn fn = (archoera_set_log_sink_fn)(void*)GetProcAddress((HMODULE)h, "archoera_transcoder_set_log_sink");
    if (!fn) return -100;
    fn(sink, min);
    return 0;
}
*/
import "C"

import "unsafe"

// transcoderOpenNative 用 LoadLibraryW 打开库（UTF-8 路径先转 UTF-16）。
func transcoderOpenNative(cPath unsafe.Pointer) unsafe.Pointer {
	return C.archoera_dlopen((*C.char)(cPath))
}

// transcoderCloseNative 用 FreeLibrary 关闭句柄。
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
