// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放器背景绘制器的共享工具：离屏缩放、整图铺满、带 alpha 的分层绘制。
///
/// 只收「与具体背景（水纹 / 流体）无关」的纯绘制编排；所有视觉数值（半径、
/// 颜色、混合模式、绘制顺序）仍由各 Painter 自己决定，这里不引入任何参数，
/// 因此抽取前后逐像素一致。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// widget 测试的 fake-async 环境无法光栅化 `Picture.toImageSync`（会得空白图），
/// 依赖离屏纹理的路径（预烘焙、低/高分辨率缩放）在测试下统一回退直绘。
bool _isFlutterTest() => Platform.environment.containsKey('FLUTTER_TEST');

/// 离屏缩放绘制：把 [paintContent] 画进 [smallPixels] 的 Picture 并同步光栅化，
/// 再以双线性缩放铺满 [size]；成功贴图返回 true。
///
/// 返回 false 时调用方应回退全分辨率直绘：
/// - `FLUTTER_TEST` 下 fake-async 无法光栅化 `toImageSync`（会得空白图）；
/// - 内容绘制或 `toImageSync` 抛异常。
///
/// 新图交给 [adoptImage] 接管（通常是状态字段）；旧图若存在交给
/// [disposePrevious] 延后一帧释放，避免当前帧仍被 sampler 引用。调用顺序与
/// 各 Painter 原实现一致（先换入新图、再贴图、最后释放旧图）。
bool paintScaledOffscreen({
  required Canvas canvas,
  required Size size,
  required ({int width, int height}) smallPixels,
  required void Function(Canvas canvas, Size size) paintContent,
  required ui.Image? Function() previousImage,
  required void Function(ui.Image image) adoptImage,
  required void Function(ui.Image previous) disposePrevious,
}) {
  if (_isFlutterTest()) return false;
  final width = smallPixels.width;
  final height = smallPixels.height;
  final recorder = ui.PictureRecorder();
  final smallCanvas = Canvas(recorder);
  final ui.Image image;
  ui.Picture? picture;
  try {
    paintContent(smallCanvas, Size(width.toDouble(), height.toDouble()));
    picture = recorder.endRecording();
    image = picture.toImageSync(width, height);
  } catch (_) {
    return false;
  } finally {
    picture?.dispose();
  }
  final previous = previousImage();
  adoptImage(image);
  drawImageFilling(
    canvas,
    Offset.zero & size,
    image,
    Paint()..filterQuality = FilterQuality.low,
  );
  if (previous != null) disposePrevious(previous);
  return true;
}

/// 把整张 [image] 缩放铺满 [rect]（过滤质量由 [paint] 决定，通常双线性）。
void drawImageFilling(Canvas canvas, Rect rect, ui.Image image, Paint paint) {
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    rect,
    paint,
  );
}

/// 以 [alpha] 执行 [draw]：`alpha >= 0.999` 直绘，否则套一层同 alpha 的
/// `saveLayer`（与各 Painter 原有的交叉淡入写法一致）。
void drawWithAlpha(Canvas canvas, Rect rect, double alpha, VoidCallback draw) {
  if (alpha >= 0.999) {
    draw();
    return;
  }
  canvas.saveLayer(rect, Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
  draw();
  canvas.restore();
}
