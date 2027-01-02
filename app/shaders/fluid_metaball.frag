#version 460 core
#include <flutter/runtime_effect.glsl>

// ArchoeraMvsync 播放页「流体」背景 —— Metaball 液态球片元着色器。
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// 四个彩色液团在标量场里漂移、融合、分裂：场强超过阈值处按加权 OkLab 混色，
// 阈值带做一圈冷白边缘光。与同组三个流体着色器共用 uniform 契约（顺序不可改）：
//   0,1 uSize | 2 uTime | 3..14 uColor0..3 | 15..17 uRandom | 18..21 uFlowParams | 22 uDither
// uFlowParams = (ballScale, speed, weightExponent, rimStrength)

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
  vec2 p = (uv - 0.5) * vec2(aspect, 1.0) * 2.0;

  float t = uTime * 0.35 * uFlowParams.y;
  float radius = max(0.1, 0.62 * uFlowParams.x);

  // 四个球心沿不同相位绕圈，速度略有差异，制造融合/分裂的节奏。
  vec2 c0 = vec2(sin(t * 0.9 + uRandom.x), cos(t * 0.7 + uRandom.y)) * 0.45;
  vec2 c1 = vec2(sin(t * 0.6 + uRandom.y + 2.1), cos(t * 0.8 + uRandom.z)) * 0.50;
  vec2 c2 = vec2(sin(t * 0.8 + uRandom.z + 4.2), cos(t * 0.5 + uRandom.x + 1.3)) * 0.40;
  vec2 c3 = vec2(sin(t * 0.5 + uRandom.x + 5.7), cos(t * 0.9 + uRandom.y + 3.4)) * 0.55;

  float eps = 0.06;
  float f0 = radius * radius / (dot(p - c0, p - c0) + eps);
  float f1 = radius * radius / (dot(p - c1, p - c1) + eps);
  float f2 = radius * radius / (dot(p - c2, p - c2) + eps);
  float f3 = radius * radius / (dot(p - c3, p - c3) + eps);
  float sum = f0 + f1 + f2 + f3;

  // 指数锐化权重，避免四色在球心处发脏。
  float e = uFlowParams.z;
  float w0 = pow(f0, e);
  float w1 = pow(f1, e);
  float w2 = pow(f2, e);
  float w3 = pow(f3, e);
  float wsum = max(w0 + w1 + w2 + w3, 1e-4);
  vec3 mixed = (uColor0 * w0 + uColor1 * w1 + uColor2 * w2 + uColor3 * w3) / wsum;

  vec3 background = uColor0 * 0.3;
  float mask = smoothstep(1.9, 2.7, sum);
  vec3 col = mix(background, mixed, mask);

  // 阈值带边缘光：L 抬高、色度收敛，像液体表面的高光。
  float rim = smoothstep(1.9, 2.4, sum) * (1.0 - smoothstep(2.4, 3.2, sum));
  vec3 highlight = vec3(clamp(col.x + 0.25, 0.0, 1.0), col.y * 0.5, col.z * 0.5);
  col = mix(col, highlight, rim * uFlowParams.w * 0.6);
  col.x = clamp(col.x, 0.0, 1.0);

  vec3 rgb = okLabToSrgb(col);
  float vignette = 0.78 + 0.22 * (1.0 - smoothstep(0.4, 1.05, length(uv - 0.5)));
  rgb *= vignette;
  if (uDither > 0.5) {
    rgb += vec3((ditherNoise(frag) - 0.5) / 255.0);
  }
  fragColor = vec4(clamp(rgb, 0.0, 1.0), 1.0);
}
