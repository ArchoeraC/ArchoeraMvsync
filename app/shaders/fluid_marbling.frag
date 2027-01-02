#version 460 core
#include <flutter/runtime_effect.glsl>

// ArchoeraMvsync 播放页「流体」背景 —— Marbling 墨流片元着色器。
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// 大理石/油膜纹：坐标先做一次 domain warp（两层 FBM 推坐标），再沿最终场值在
// OkLab 四色间分段混色，最后叠一层「墨脉」高光。与同组三个流体着色器共用
// uniform 契约（顺序不可改）：
//   0..1 uSize | 2 uTime | 3..14 uColor0..3 | 15..17 uRandom | 18..21 uFlowParams | 22 uDither
// uFlowParams = (warpAmplitude, frequency, veinStrength, phase)

precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform vec3 uColor0;
uniform vec3 uColor1;
uniform vec3 uColor2;
uniform vec3 uColor3;
uniform vec3 uRandom;
uniform vec4 uFlowParams;
uniform float uDither;

out vec4 fragColor;

const float PI = 3.141592653589793;

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

float valueNoise(vec2 p) {
  vec2 cell = floor(p);
  vec2 offset = fract(p);
  vec2 eased = offset * offset * (3.0 - 2.0 * offset);
  float a = hash21(cell);
  float b = hash21(cell + vec2(1.0, 0.0));
  float c = hash21(cell + vec2(0.0, 1.0));
  float d = hash21(cell + vec2(1.0, 1.0));
  return mix(mix(a, b, eased.x), mix(c, d, eased.x), eased.y);
}

float fbm2(vec2 p) {
  float sum = valueNoise(p) * 0.6;
  sum += valueNoise(p * 2.03 + 13.7) * 0.3;
  sum += valueNoise(p * 4.01 + 7.1) * 0.1;
  return sum;
}

float ditherNoise(vec2 p) {
  return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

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

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 uv = frag / uSize;

  float aspect = uSize.x / max(uSize.y, 1.0);
  vec2 p = (uv - 0.5) * vec2(aspect, 1.0) * uFlowParams.y;

  float t = uTime * 0.05;
  vec2 drift = uRandom.xy;

  // 第一层 warp：两个方向的噪声把采样坐标推开。
  vec2 q = vec2(
      fbm2(p + drift + vec2(t, -t)),
      fbm2(p + vec2(5.2, 1.3) - uRandom.yz + vec2(-t, t)));

  // 第二层 warp：沿 q 继续推，形成大理石特有的折返纹。
  vec2 r = vec2(
      fbm2(p + 2.2 * q + vec2(1.7, 9.2) + t * 0.8),
      fbm2(p + 2.2 * q + vec2(8.3, 2.8) - t * 0.7));

  float f = fbm2(p + 2.6 * r);
  float v = clamp(
      0.5 + (f - 0.5) * 1.6 + (r.x - 0.5) * uFlowParams.x * 1.4,
      0.0, 1.0);

  vec3 c01 = mix(uColor0, uColor1, smoothstep(0.0, 0.55, v));
  vec3 c23 = mix(uColor2, uColor3, smoothstep(0.45, 1.0, v));
  vec3 col = mix(c01, c23, smoothstep(0.35, 0.65, v));

  // 墨脉：场值跨过中线的极窄带提亮，给纹理一条流动的「笔锋」。
  float vein = 1.0 - smoothstep(0.0, 0.045, abs(f - 0.5));
  col = mix(col, uColor3, vein * 0.18 * uFlowParams.z);
  col.x = clamp(col.x, 0.0, 1.0);

  vec3 rgb = okLabToSrgb(col);
  float vignette = 0.76 + 0.24 * (1.0 - smoothstep(0.35, 1.05, length(uv - 0.5)));
  rgb *= vignette;
  if (uDither > 0.5) {
    rgb += vec3((ditherNoise(frag) - 0.5) / 255.0);
  }
  fragColor = vec4(clamp(rgb, 0.0, 1.0), 1.0);
}
