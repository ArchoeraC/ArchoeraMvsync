// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../fluid_mesh.dart';

/// 位移贴图的**几何数据**（烘焙前的 CPU 侧结果，便于单测）。
class FluidWarpMesh {
  FluidWarpMesh({
    required this.resolution,
    required this.positions,
    required this.colors,
    required this.indices,
  });

  final int resolution;

  /// 画布坐标（[0,resolution]²）——烘焙图的顶点位置。
  final Float32List positions;

  /// ARGB：R = v_uv.x、G = v_uv.y、B = 0、A = 255。
  final Int32List colors;

  final Uint16List indices;
}

// ── gl-matrix 风格 4×4（列主序存储）逐行照搬，保证与上游逐位一致 ─────────────
// 存储约定：m[col * 4 + row]。

/// 上游 `BHPMesh` 的 Hermite 基矩阵 H（`Mat4.fromValues(...)` 列主序）。
final Float64List _kH = Float64List.fromList([
  2, -2, 1, 1, //
  -3, 3, -2, -1, //
  0, 0, 1, 0, //
  1, 0, 0, 0, //
]);

/// `H` 的转置（上游 `H_T`）。
final Float64List _kHT = _mat4Transpose(_kH);

Float64List _mat4Transpose(Float64List m) {
  final o = Float64List(16);
  for (var r = 0; r < 4; r++) {
    for (var c = 0; c < 4; c++) {
      o[c * 4 + r] = m[r * 4 + c];
    }
  }
  return o;
}

/// `out = a * b`（gl-matrix `Mat4.mul`）。
Float64List _mat4Mul(Float64List a, Float64List b) {
  final o = Float64List(16);
  for (var c = 0; c < 4; c++) {
    for (var r = 0; r < 4; r++) {
      var s = 0.0;
      for (var k = 0; k < 4; k++) {
        s += a[k * 4 + r] * b[c * 4 + k];
      }
      o[c * 4 + r] = s;
    }
  }
  return o;
}

/// `out = m * a`（gl-matrix `Vec4.transformMat4`）。
void _vec4Transform(Float64List out, Float64List a, Float64List m) {
  for (var r = 0; r < 4; r++) {
    out[r] = m[r] * a[0] + m[4 + r] * a[1] + m[8 + r] * a[2] + m[12 + r] * a[3];
  }
}

/// 上游 `meshCoefficients`：把控制点位置/切线铺成几何矩阵 M（列主序数组）。
Float64List _meshCoefficients(
  FluidControlPoint p00,
  FluidControlPoint p01,
  FluidControlPoint p10,
  FluidControlPoint p11,
  int axis, // 0 = x, 1 = y
) {
  double l(FluidControlPoint p) => axis == 0 ? p.x : p.y;
  double u(FluidControlPoint p) => axis == 0 ? p.ux : p.uy;
  double v(FluidControlPoint p) => axis == 0 ? p.vx : p.vy;
  final o = Float64List(16);
  o[0] = l(p00);
  o[1] = l(p01);
  o[2] = v(p00);
  o[3] = v(p01);
  o[4] = l(p10);
  o[5] = l(p11);
  o[6] = v(p10);
  o[7] = v(p11);
  o[8] = u(p00);
  o[9] = u(p01);
  o[10] = 0;
  o[11] = 0;
  o[12] = u(p10);
  o[13] = u(p11);
  o[14] = 0;
  o[15] = 0;
  return o;
}

/// 上游 `precomputeMatrix`：`H_T · Mᵀ · H`。
Float64List _precomputeMatrix(Float64List m) =>
    _mat4Mul(_kHT, _mat4Mul(_mat4Transpose(m), _kH));

/// 由控制点网格构建**位移贴图几何**（前向栅格化：位置 = 未 aspect 校正的
/// NDC `pos`，颜色 = 纹理坐标 `v_uv`）。
///
/// 缓冲区布局对齐上游 `Mesh.resize`/`updateMesh`（列 = `cy*subdiv+u`、
/// 行 = `cx*subdiv+v`），因此三角形绘制顺序与折叠覆盖结果一致。
FluidWarpMesh buildFluidWarpMesh(
  FluidControlPointPreset preset, {
  int resolution = kFluidWarpResolution,
  int subdiv = kFluidSubdiv,
}) {
  final cp = buildFluidControlPoints(preset);
  final w = preset.width;
  final h = preset.height;
  final vertexWidth = (w - 1) * subdiv;
  final vertexHeight = (h - 1) * subdiv;
  final vertexCount = vertexWidth * vertexHeight;
  final positions = Float32List(vertexCount * 2);
  final colors = Int32List(vertexCount);
  final indices = Uint16List((vertexWidth - 1) * (vertexHeight - 1) * 6);

  final subDivM1 = subdiv - 1;
  final invTH = 1 / (subDivM1 * (h - 1));
  final invTW = 1 / (subDivM1 * (w - 1));
  // 每个细分索引的幂次向量 [n³, n², n, 1]（对齐上游 normPowers）。
  final normPowers = List<Float64List>.generate(subdiv, (i) {
    final n = i / subDivM1;
    return Float64List.fromList([n * n * n, n * n, n, 1]);
  });

  final res = resolution.toDouble();
  final tUx = Float64List(4);
  final tUy = Float64List(4);

  for (var cx = 0; cx < w - 1; cx++) {
    for (var cy = 0; cy < h - 1; cy++) {
      final p00 = cp[cy * w + cx];
      final p01 = cp[(cy + 1) * w + cx];
      final p10 = cp[cy * w + cx + 1];
      final p11 = cp[(cy + 1) * w + cx + 1];

      final xAcc = _precomputeMatrix(_meshCoefficients(p00, p01, p10, p11, 0));
      final yAcc = _precomputeMatrix(_meshCoefficients(p00, p01, p10, p11, 1));

      final sX = cx / (w - 1);
      final sY = cy / (h - 1);

      for (var u = 0; u < subdiv; u++) {
        final pu = normPowers[u];
        _vec4Transform(tUx, pu, xAcc);
        _vec4Transform(tUy, pu, yAcc);
        final col = cy * subdiv + u;
        for (var v = 0; v < subdiv; v++) {
          final pv = normPowers[v];
          final px =
              pv[0] * tUx[0] + pv[1] * tUx[1] + pv[2] * tUx[2] + pv[3] * tUx[3];
          final py =
              pv[0] * tUy[0] + pv[1] * tUy[1] + pv[2] * tUy[2] + pv[3] * tUy[3];
          final row = cx * subdiv + v;
          final idx = col + row * vertexWidth;
          positions[2 * idx] = (px * 0.5 + 0.5) * res;
          positions[2 * idx + 1] = (0.5 - py * 0.5) * res;

          final uvX = (sX + v * invTH).clamp(0.0, 1.0);
          final uvY = (1 - sY - u * invTW).clamp(0.0, 1.0);
          final r = (uvX * 255).round().clamp(0, 255);
          final g = (uvY * 255).round().clamp(0, 255);
          colors[idx] = (0xFF << 24) | (r << 16) | (g << 8);
        }
      }
    }
  }

  var k = 0;
  for (var y = 0; y < vertexHeight - 1; y++) {
    for (var x = 0; x < vertexWidth - 1; x++) {
      final a = y * vertexWidth + x;
      final b = a + 1;
      final c = a + vertexWidth;
      final d = c + 1;
      indices[k++] = a;
      indices[k++] = b;
      indices[k++] = c;
      indices[k++] = b;
      indices[k++] = d;
      indices[k++] = c;
    }
  }

  return FluidWarpMesh(
    resolution: resolution,
    positions: positions,
    colors: colors,
    indices: indices,
  );
}

/// 烘焙位移贴图（`drawVertices` + `toImageSync`）。
///
/// 用 `BlendMode.dst`：按 `Canvas.drawVertices` 文档，dst = 只取顶点色（忽略
/// paint）。关闭抗锯齿避免边缘混色。测试环境（`FLUTTER_TEST`）无法光栅化
/// `Picture.toImageSync`，返回 null，调用方回退直铺。
ui.Image? bakeFluidWarpImage(FluidWarpMesh mesh) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return null;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final vertices = ui.Vertices.raw(
    ui.VertexMode.triangles,
    mesh.positions,
    colors: mesh.colors,
    indices: mesh.indices,
  );
  canvas.drawVertices(
    vertices,
    ui.BlendMode.dst,
    ui.Paint()..isAntiAlias = false,
  );
  final pic = recorder.endRecording();
  try {
    return pic.toImageSync(mesh.resolution, mesh.resolution);
  } finally {
    pic.dispose();
  }
}
