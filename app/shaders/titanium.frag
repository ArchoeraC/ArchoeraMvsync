#version 460 core
#include <flutter/runtime_effect.glsl>

// ArchoeraMvsync 播放页「流沙」背景（对齐上游 AMLL TitaniumRenderer）。
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// 上游实现：https://github.com/amll-dev/applemusic-like-lyrics
// `@applemusic-like-lyrics/core` 0.7.2 `src/bg-render/titanium/index.ts`
// 及其 `titanium.frag.glsl`（AGPL-3.0-only）。
//
// 全程序化：解析高度场（锋线 + 沙丘）计算法线/光照，再以格子哈希生成两层
// 金属沙粒（粗/细）与闪粉；零纹理采样，每帧一次全屏片元绘制。
//
// uniform 的浮点索引按下方声明顺序（忽略 sampler，本 shader 无 sampler）：
//   0,1 uSize | 2 uAspect | 3 uColorTime | 4 uFlowTime | 5 uFlowSpeed
//   6..8 uColor0 | 9..11 uColor1 | 12..14 uColor2 | 15..17 uColor3
//   18..20 uSeed | 21..23 uCrestMotion | 24,25 uGrainOffset
//   26..29 uMetal | 30 uLyricScrim | 31 uLowFreq | 32 uEnableDithering
// 见 Dart 侧 TitaniumUniforms
// （app/lib/widgets/player/background/titanium_shader.dart）。

precision highp float;

uniform vec2 uSize; // 画布尺寸（离屏渲染时为降分辨率尺寸）
uniform float uAspect; // 画布宽高比
uniform float uColorTime; // 颜色循环相位（0~1）
uniform float uFlowTime; // 粒子流时间（秒）
uniform float uFlowSpeed; // 粒子流速度（屏幕 UV / 秒）
uniform vec3 uColor0; // 四角主题色（OkLab）
uniform vec3 uColor1;
uniform vec3 uColor2;
uniform vec3 uColor3;
uniform vec3 uSeed; // 实例固定随机相位
uniform vec3 uCrestMotion; // 锋线姿态：xy 相位偏移、z 纵向偏移
uniform vec2 uGrainOffset; // 颗粒纹理固定偏移
uniform vec4 uMetal; // x=颗粒 y=闪粉 z=高光 w=金属化
uniform float uLyricScrim; // 有歌词时收敛程度 0~1
uniform float uLowFreq; // 平滑低频音量 0~1
uniform float uEnableDithering; // >0.5 开启抖动

out vec4 fragColor;

const vec3 LUMA_WEIGHT = vec3(0.2126, 0.7152, 0.0722);
const vec3 TITANIUM_TINT = vec3(1.02, 1.0, 0.97);
const vec3 HIGHLIGHT_COLOR = vec3(1.0, 0.99, 0.96);

float encodeSrgb(float channel) {
  return channel <= 0.0031308
      ? 12.92 * channel
      : 1.055 * pow(max(channel, 0.0), 1.0 / 2.4) - 0.055;
}

vec3 okLabToSrgb(vec3 color) {
  float lRoot = color.x + 0.3963377774 * color.y + 0.2158037573 * color.z;
  float mRoot = color.x - 0.1055613458 * color.y - 0.0638541728 * color.z;
  float sRoot = color.x - 0.0894841775 * color.y - 1.2914855480 * color.z;
  float l = lRoot * lRoot * lRoot;
  float m = mRoot * mRoot * mRoot;
  float s = sRoot * sRoot * sRoot;
  vec3 linearColor = vec3(
      4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
      -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
  return vec3(
      encodeSrgb(linearColor.r),
      encodeSrgb(linearColor.g),
      encodeSrgb(linearColor.b));
}

float interleavedGradientNoise(vec2 position) {
  return fract(52.9829189 * fract(dot(position, vec2(0.06711056, 0.00583715))));
}

vec4 hashGrid(vec2 cell) {
  vec4 p = fract(vec4(cell.xyxy) * vec4(0.1031, 0.1030, 0.0973, 0.1099));
  p += dot(p, p.wzxy + 33.33);
  return fract((p.xxyz + p.yzzw) * p.zywx);
}

const float MICRO_CELLS = 256.0;
const float HASH_PERIOD = 256.0;
const float GLINT_CELLS = 140.0;
const float SPARKLE_THRESHOLD = 0.95;
const float BRIGHT_FACE_PARTICLE_GAIN = 0.6;
const float BRIGHT_FACE_RAMP_START = 0.3;
const float BRIGHT_FACE_RAMP_END = 0.6;

vec4 sampleSandLayer(
    vec2 point,
    float scale,
    vec2 shift,
    vec2 flowOffset,
    vec3 surfaceNormal,
    vec3 halfDir,
    float gate) {
  vec2 warped = point +
      0.08 * vec2(
          sin(point.y * 2.7 + uSeed.x * 3.0),
          cos(point.x * 2.3 + uSeed.y * 2.0));
  vec2 base = warped * (scale * MICRO_CELLS);
  base += vec2(sin(base.y * 0.11 + uSeed.x), cos(base.x * 0.09 + uSeed.y)) * 0.6;
  vec2 grid = base + shift + mod(flowOffset * (scale * MICRO_CELLS), vec2(HASH_PERIOD));
  vec2 cell = floor(grid);
  vec2 local = fract(grid);
  vec4 rnd = hashGrid(mod(cell, HASH_PERIOD));
  float brightness = rnd.z;
  float presentRand = rnd.w;
  float sparkleRand = fract(rnd.z * 43.1 + rnd.w * 91.7);

  float threshold = mix(0.73, 0.37, gate);
  float present = smoothstep(threshold, threshold + 0.14, presentRand);
  vec2 offset = (rnd.xy - 0.5) * 0.6;
  float radius = (0.3 + 0.3 * brightness) * mix(0.55, 1.0, gate);
  float distanceToCenter = length(local - 0.5 - offset) / max(radius, 1e-3);
  float mask = smoothstep(1.0, 0.5, distanceToCenter) * present;
  float pixelsPerCell = uSize.y / (scale * MICRO_CELLS);
  mask *= clamp(radius * pixelsPerCell, 0.2, 1.0);
  vec4 posRand = hashGrid(floor(point * GLINT_CELLS + shift * 97.0));
  vec3 grainNormal = normalize(
      surfaceNormal +
      vec3((rnd.xy - 0.5) * 0.8 + (posRand.xy - 0.5) * 1.4, 0.0));
  float sparkle = step(SPARKLE_THRESHOLD, sparkleRand);
  float alignment = dot(grainNormal, halfDir);
  float light = smoothstep(
      mix(0.74, 0.42, sparkle),
      mix(0.94, 0.8, sparkle),
      alignment);
  float glintGain = mix(0.9, 3.2, sparkle);

  return vec4(mask, light * mask * glintGain, brightness * mask, 0.0);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  // 上游 WebGL gl_FragCoord 原点在左下；Flutter 在左上，翻转 y 以保持
  // 锋线/光照方向一致。
  vec2 uv = vec2(frag.x / uSize.x, 1.0 - frag.y / uSize.y);
  vec2 point = vec2((uv.x - 0.5) * uAspect, uv.y - 0.5);
  float colorPhase = uColorTime * 6.28318530718;

  vec2 warp = vec2(
      sin(point.y * 1.7 + colorPhase + uSeed.x),
      cos(point.x * 1.4 - colorPhase * 2.0 + uSeed.y)) * 0.08;
  vec2 blended = point + warp;
  float blendX = smoothstep(-0.6, 0.6, blended.x);
  float blendY = smoothstep(-0.6, 0.6, blended.y);
  vec3 okLab = mix(
      mix(uColor2, uColor3, blendX),
      mix(uColor0, uColor1, blendX),
      blendY);
  vec3 base = okLabToSrgb(okLab);

  float luma = dot(base, LUMA_WEIGHT);
  base += TITANIUM_TINT * 0.02 * uMetal.z;
  vec3 color = mix(base, vec3(luma) * TITANIUM_TINT, uMetal.w);

  vec3 lightDir = normalize(vec3(0.18 + 0.3 * sin(colorPhase), 0.8, 0.55));
  vec3 halfDir = normalize(lightDir + vec3(0.0, 0.0, 1.0));

  float f1 = point.y -
      (0.45 * sin(point.x * 1.6 + uSeed.x + uCrestMotion.x) +
       0.10 * sin(point.x * 3.4 + uSeed.y + uCrestMotion.y)) -
      uCrestMotion.z;
  float slope1 = -0.45 * 1.6 * cos(point.x * 1.6 + uSeed.x + uCrestMotion.x) -
      0.10 * 3.4 * cos(point.x * 3.4 + uSeed.y + uCrestMotion.y);

  float crest = f1;
  float crestProximity = exp(-crest * crest * 6.0);

  const float RIDGE_WIDTH = 0.018;
  float ridgeHeight = 0.55 + 0.15 * sin(point.x * 1.1 + uSeed.z * 4.0);
  float ridgeSlope = -ridgeHeight * crest / sqrt(crest * crest + RIDGE_WIDTH * RIDGE_WIDTH);
  float duneX = point.x * 1.8 + uSeed.x * 3.0;
  float duneY = point.y * 2.4 + point.x * 0.6 + uSeed.y * 5.0;
  float dhdx = ridgeSlope * (-slope1) + 0.10 * 1.8 * cos(duneX) + 0.10 * 0.6 * cos(duneY);
  float dhdy = ridgeSlope + 0.10 * 2.4 * cos(duneY);
  vec3 surfaceNormal = normalize(vec3(-dhdx, -dhdy, 1.0));

  float diffuse = max(dot(surfaceNormal, lightDir), 0.0);
  color *= 0.16 + 0.95 * diffuse;
  color *= mix(1.0, mix(0.48, 1.0, crestProximity), diffuse);
  color += TITANIUM_TINT * (diffuse * 0.05 + (1.0 - diffuse) * 0.015) * uMetal.z;
  float lightLevel = clamp(diffuse * mix(0.35, 1.0, crestProximity), 0.0, 1.0);
  float grainGate = 0.1 + 0.9 * lightLevel * lightLevel;
  grainGate *= mix(0.7, 1.0, smoothstep(0.06, 0.45, luma));

  float centerSlope = -0.45 * 1.6 * cos(uSeed.x) - 0.10 * 3.4 * cos(uSeed.y);
  vec2 tangent = normalize(vec2(1.0, -centerSlope));
  float directionSign = step(0.0, f1) * 2.0 - 1.0;
  const float FINE_SPEED = 1.35;
  vec2 flowOffset = tangent * directionSign * (uFlowTime * uFlowSpeed);
  vec2 grainPoint = point + uGrainOffset;

  vec4 coarse = sampleSandLayer(
      grainPoint, 0.9, vec2(0.0), flowOffset, surfaceNormal, halfDir, grainGate);
  vec4 fine = sampleSandLayer(
      grainPoint, 2.9, vec2(0.37, 0.61), flowOffset * FINE_SPEED,
      surfaceNormal, halfDir, grainGate);
  float sandMask = max(coarse.x, fine.x);
  float glint = max(coarse.y, fine.y);
  float grainBrightness = (coarse.z + fine.z) / max(coarse.x + fine.x, 1e-3);

  float grainGain = mix(0.34, 1.0, smoothstep(0.0, 0.6, diffuse)) *
      mix(0.32, 1.0, crestProximity);
  grainGain *= mix(1.0, 0.7, uLyricScrim);

  float brightFaceGain = mix(
      1.0,
      BRIGHT_FACE_PARTICLE_GAIN,
      smoothstep(BRIGHT_FACE_RAMP_START, BRIGHT_FACE_RAMP_END, diffuse));

  color += HIGHLIGHT_COLOR * sandMask * (0.015 + 0.04 * grainBrightness) *
      uMetal.x * grainGain * brightFaceGain;
  color += HIGHLIGHT_COLOR * glint * (0.65 + 0.35 * grainBrightness) *
      (0.35 + 0.65 * diffuse) * uMetal.y * grainGain * brightFaceGain;

  color *= 1.0 + (grainBrightness - 0.5) * 0.04 * uMetal.x;
  color *= mix(1.0, 0.86, uLyricScrim);
  color *= 1.0 - 0.08 * uLowFreq;
  color = color / (1.0 + max(color, 0.0) * (0.28 + 0.35 * uLyricScrim));

  if (uEnableDithering > 0.5) {
    float dither = interleavedGradientNoise(frag) - 0.5;
    color += vec3(dither / 255.0);
  }

  fragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
}
