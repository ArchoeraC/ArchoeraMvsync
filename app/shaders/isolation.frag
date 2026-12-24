#version 460 core
#include <flutter/runtime_effect.glsl>

// ArchoeraMvsync 播放页「Isolation / 四色流动渐变」片元着色器。
// 移植自 AMLL IsolationRenderer（AGPL-3.0-only，源自 Storyteller-Studios/Cirrus）。
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// 浮点 uniform 布局（顺序须与 IsolationUniforms 一致）：
// 0,1 uSize | 2 uTime | 3..14 uColor0..3 | 15..17 uRandom
// 18..21 uFlowParams | 22 uAngleJitter | 23 uEnableLightWave | 24 uEnableDithering

precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform vec3 uColor0;
uniform vec3 uColor1;
uniform vec3 uColor2;
uniform vec3 uColor3;
uniform vec3 uRandom;
uniform vec4 uFlowParams;
uniform float uAngleJitter;
uniform float uEnableLightWave;
uniform float uEnableDithering;

out vec4 fragColor;

const float PI = 3.141592653589793;

vec2 rotatePoint(vec2 point, float angle) {
  float sine = sin(angle);
  float cosine = cos(angle);
  return vec2(
      point.x * cosine - point.y * sine,
      point.x * sine + point.y * cosine);
}

vec2 gradientHash(vec2 point) {
  return fract(
      sin(vec2(
              dot(point, vec2(127.1, 311.7)),
              dot(point, vec2(269.5, 183.3)))) *
      43758.5453);
}

float gradientNoise(vec2 point) {
  vec2 cell = floor(point);
  vec2 offset = fract(point);
  vec2 eased = offset * offset * (3.0 - 2.0 * offset);
  float lower = mix(
      dot(-1.0 + 2.0 * gradientHash(cell), offset),
      dot(-1.0 + 2.0 * gradientHash(cell + vec2(1.0, 0.0)), offset - vec2(1.0, 0.0)),
      eased.x);
  float upper = mix(
      dot(-1.0 + 2.0 * gradientHash(cell + vec2(0.0, 1.0)), offset - vec2(0.0, 1.0)),
      dot(-1.0 + 2.0 * gradientHash(cell + vec2(1.0, 1.0)), offset - vec2(1.0, 1.0)),
      eased.x);
  return 0.5 + 0.5 * mix(lower, upper, eased.y);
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

vec3 applyLightWave(vec3 okLabColor, vec2 uv) {
  vec2 point = -1.0 + 1.5 * uv;
  float x = point.x;
  float y = point.y;
  float time = uTime * 0.2;
  float yPhase = y / 0.3;
  float xPhase = x / 0.2;
  float timeWarp = cos(sin(time) * 2.0) * 0.1;
  float movement = (x + y) * 0.001 + timeWarp + sin(x * 0.01);
  float wave1 = sin(yPhase + 2.0 * time + uRandom.x) * 0.5 - yPhase - xPhase * 0.5;
  float wave2 = cos(
      wave1 +
      sin(movement + time) +
      sin(y * 0.025 + time) +
      sin((x + y) * 0.01) * 3.0 +
      uRandom.y);
  float wave3 = abs(
      sin(
          wave2 +
          cos(yPhase + time + xPhase + wave2) +
          cos(xPhase) +
          sin(x * 0.001) +
          uRandom.z));
  okLabColor.x = clamp(okLabColor.x * (1.1 - 0.1 * wave3), 0.0, 1.0);
  return okLabToSrgb(okLabColor);
}

float interleavedGradientNoise(vec2 position) {
  return fract(52.9829189 * fract(dot(position, vec2(0.06711056, 0.00583715))));
}

vec3 screenSpaceDither(vec2 screenPosition) {
  vec2 position = screenPosition + uRandom.xy * 97.0;
  vec3 noise = vec3(
      interleavedGradientNoise(position),
      interleavedGradientNoise(position + vec2(17.0, 59.0)),
      interleavedGradientNoise(position + vec2(71.0, 23.0)));
  return (noise - 0.5) / 255.0;
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 uv = vec2(frag.x / uSize.x, 1.0 - frag.y / uSize.y);
  vec2 gradientPoint = uv - 0.5;
  float degree = gradientNoise(
      vec2(
          uTime * 0.1 + uRandom.x * 0.07,
          gradientPoint.x * gradientPoint.y + uRandom.y * 0.07));
  float noiseAngle = ((degree - 0.5) * 720.0 + 180.0) * PI / 180.0;
  gradientPoint = rotatePoint(gradientPoint, noiseAngle + uAngleJitter);

  float frequency = uFlowParams.x;
  float amplitude = uFlowParams.y;
  float speed = uTime * uFlowParams.z;
  gradientPoint.x += sin(gradientPoint.y * frequency + speed) / amplitude;
  gradientPoint.y += sin(gradientPoint.x * frequency * 1.5 + speed) / (amplitude * 0.5);

  float rotatedX = rotatePoint(gradientPoint, uFlowParams.w).x;
  float horizontal = smoothstep(-0.3, 0.2, rotatedX);
  vec3 okLabColor = mix(
      mix(uColor0, uColor1, horizontal),
      mix(uColor2, uColor3, horizontal),
      1.0 - smoothstep(-0.3, 0.5, gradientPoint.y));
  vec3 color = uEnableLightWave > 0.5
      ? applyLightWave(okLabColor, uv)
      : okLabToSrgb(okLabColor);

  if (uEnableDithering > 0.5) {
    color += screenSpaceDither(frag);
  }

  fragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
}
