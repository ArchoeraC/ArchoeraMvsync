#version 460 core
#include <flutter/runtime_effect.glsl>

// ArchoeraMvsync 播放页「流体」背景 —— Twist 涡旋片元着色器。
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// 观感取自 Apple Music 背景渐变的逆推实现（径向 twist 坐标扭曲 + 四色径向混色）。
// 与同组三个流体着色器共用同一 uniform 契约（顺序不可改）：
//   0,1 uSize | 2 uTime | 3..14 uColor0..3 | 15..17 uRandom | 18..21 uFlowParams | 22 uDither
// uFlowParams = (twistRadius, twistAngle, radialScale, phase)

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

  // 封面取色在 OkLab 空间混色；p 做 aspect 校正，保证涡旋是圆形而非椭圆。
  float aspect = uSize.x / max(uSize.y, 1.0);
  vec2 p = (uv - 0.5) * vec2(aspect, 1.0);

  float t = uTime * 0.08;
  vec2 offset = vec2(
      cos(uRandom.x + t * 0.7),
      sin(uRandom.y + t * 0.6)) * 0.18;

  float radius = max(0.2, uFlowParams.x);
  float angle = uFlowParams.y * (0.85 + 0.15 * sin(t * 1.7 + uRandom.z));

  // 径向 twist：越靠近圆心扭得越多，半径平方让中心过渡更柔。
  vec2 q = p - offset;
  float dist = length(q);
  float ratio = clamp((radius - dist) / radius, 0.0, 1.0);
  float twistAngle = ratio * ratio * angle * PI;
  float s = sin(twistAngle);
  float c = cos(twistAngle);
  q = vec2(q.x * c - q.y * s, q.x * s + q.y * c) + offset;

  // 整体缓慢旋转，避免长时间停留后画面静止。
  float spin = t * 0.5 + uRandom.z;
  float spinSin = sin(spin);
  float spinCos = cos(spin);
  q = vec2(q.x * spinCos - q.y * spinSin, q.x * spinSin + q.y * spinCos);

  float r = length(q * vec2(1.0, 0.92));

  // 角度权重必须周期连续，否则 0/2π 处会出现一条硬缝；用四瓣 cos² 权重归一。
  float theta = atan(q.y, q.x) + uFlowParams.w;
  vec4 w = vec4(
      pow(max(0.0, cos(theta)), 2.0),
      pow(max(0.0, cos(theta - 1.5707963)), 2.0),
      pow(max(0.0, cos(theta - 3.1415926)), 2.0),
      pow(max(0.0, cos(theta - 4.7123890)), 2.0));
  float wsum = max(w.x + w.y + w.z + w.w, 1e-4);
  vec3 col = (uColor0 * w.x + uColor1 * w.y + uColor2 * w.z + uColor3 * w.w) / wsum;

  // 外圈向主色收敛，中心用最亮一档提亮，形成径向层次。
  col = mix(col, uColor3, (1.0 - smoothstep(0.0, 0.9 * uFlowParams.z, r)) * 0.25);
  col = mix(col, uColor0, smoothstep(0.45 * uFlowParams.z, 1.25 * uFlowParams.z, r) * 0.35);
  col.x = clamp(col.x, 0.0, 1.0);

  vec3 rgb = okLabToSrgb(col);
  float vignette = 0.75 + 0.25 * (1.0 - smoothstep(0.35, 1.0, length(uv - 0.5)));
  rgb *= vignette;
  if (uDither > 0.5) {
    rgb += vec3((ditherNoise(frag) - 0.5) / 255.0);
  }
  fragColor = vec4(clamp(rgb, 0.0, 1.0), 1.0);
}
