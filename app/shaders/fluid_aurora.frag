#version 460 core
#include <flutter/runtime_effect.glsl>

// ArchoeraMvsync 播放页「流体」背景 —— Aurora 极光带片元着色器。
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// FBM 噪声驱动的彩带流场：横向噪声把竖向条带推成流动的极光带，带间以 OkLab
// 四色渐变过渡，上下边缘向夜色收敛。与同组三个流体着色器共用 uniform 契约
// （顺序不可改）：
//   0,1 uSize | 2 uTime | 3..14 uColor0..3 | 15..17 uRandom | 18..21 uFlowParams | 22 uDither
// uFlowParams = (bandFrequency, noiseAmplitude, sharpness, phase)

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
  vec2 p = (uv - 0.5) * vec2(aspect, 1.0);

  float t = uTime * 0.06;
  vec2 drift = vec2(t * 0.35, -t * 0.22) + uRandom.xy;

  float n1 = fbm2(p * 1.7 + drift);
  float n2 = fbm2(p * 3.1 - drift * 1.4 + 11.3);

  // 竖向条带被两层噪声推开，形成悬在夜空里的极光带。
  float bandCoord = uv.y * uFlowParams.x +
      (n1 - 0.5) * uFlowParams.y * 2.0 +
      (n2 - 0.5) * 0.5;
  float band = 0.5 + 0.5 * sin(bandCoord * PI * 2.0 + uFlowParams.w + uTime * 0.15);
  band = pow(clamp(band, 0.0, 1.0), uFlowParams.z);

  float ribbon = smoothstep(0.12, 0.9, band);
  float glow = smoothstep(0.0, 0.75, band) * 0.45;

  vec3 cA = mix(uColor0, uColor1, smoothstep(0.15, 0.85, uv.x + (n1 - 0.5) * 0.4));
  vec3 cB = mix(uColor2, uColor3, smoothstep(0.15, 0.85, 1.0 - uv.y + (n2 - 0.5) * 0.3));

  vec3 col = mix(cA, cB, ribbon);
  col = mix(col, cB, glow);

  // 上下向夜色收敛，避免整屏过亮压住歌词。
  float fade = smoothstep(0.0, 0.35, uv.y) * (1.0 - smoothstep(0.65, 1.0, uv.y));
  vec3 night = cA * 0.35;
  night.x = clamp(night.x, 0.0, 1.0);
  col = mix(night, col, 0.35 + 0.65 * fade);
  col.x = clamp(col.x, 0.0, 1.0);

  vec3 rgb = okLabToSrgb(col);
  if (uDither > 0.5) {
    rgb += vec3((ditherNoise(frag) - 0.5) / 255.0);
  }
  fragColor = vec4(clamp(rgb, 0.0, 1.0), 1.0);
}
