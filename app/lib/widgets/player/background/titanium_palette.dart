// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流沙背景的**封面取色**：直方图 → K-Means / 八叉树 / 自动择优 → OkLab。
///
/// 逐行移植自上游 AMLL `@applemusic-like-lyrics/core` 0.7.2 的
/// `src/bg-render/palette/*`（AGPL-3.0-only；其自身移植自
/// Storyteller-Studios/Impressionist，MIT）。只在封面变化 / 取色算法切换时
/// 运行一次，结果以 OkLab 交给片元着色器混色与光照。
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// sRGB 或 Lab 三分量颜色（0..255 或 OkLab/Lab 值）。
typedef ColorVec3 = List<double>;

/// 直方图中的一项：颜色 + 出现次数。
class ColorCount {
  ColorCount(this.color, this.count);

  final ColorVec3 color;
  int count;
}

/// 取色算法标识（与设置项 `playerBgTitaniumPaletteAlgorithm` 一致）。
const String kPaletteAlgorithmAuto = 'auto';
const String kPaletteAlgorithmKMeans = 'kmeans';
const String kPaletteAlgorithmOctTree = 'octtree';
const Set<String> paletteAlgorithms = {
  kPaletteAlgorithmAuto,
  kPaletteAlgorithmKMeans,
  kPaletteAlgorithmOctTree,
};

/// 流沙调色板颜色数量（对齐上游 `COLOR_COUNT = 4`）。
const int kTitaniumColorCount = 4;

/// 上游还没拿到封面时的中性深色配色（sRGB 0..1）。
const List<ColorVec3> kTitaniumDefaultColors = [
  [0.13, 0.13, 0.15],
  [0.10, 0.10, 0.12],
  [0.17, 0.17, 0.19],
  [0.11, 0.11, 0.13],
];

/// 颜色直方图：跳过全透明像素，半透明按原色计入（对齐上游
/// `buildColorHistogram`，Map 插入顺序决定后续随机种子）。
List<ColorCount> buildColorHistogramFromRgba(Uint8List rgba, int width, int height) {
  final counts = <int, int>{};
  final limit = math.min(rgba.length, width * height * 4);
  for (var i = 0; i + 3 < limit; i += 4) {
    if (rgba[i + 3] == 0) continue;
    final key = (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return [
    for (final entry in counts.entries)
      ColorCount(
        [
          ((entry.key >> 16) & 0xff).toDouble(),
          ((entry.key >> 8) & 0xff).toDouble(),
          (entry.key & 0xff).toDouble(),
        ],
        entry.value,
      ),
  ];
}

// ── 色彩空间工具（对齐 color-utilities.ts）──────────────────────────────

double _channelToLinear(double value) =>
    value <= 0.04045 ? value / 12.92 : math.pow((value + 0.055) / 1.055, 2.4).toDouble();

/// sRGB（0..1）→ OkLab。
ColorVec3 srgbToOkLab(ColorVec3 rgb) {
  final linearRed = _channelToLinear(rgb[0]);
  final linearGreen = _channelToLinear(rgb[1]);
  final linearBlue = _channelToLinear(rgb[2]);
  final l = math.pow(
    0.4122214708 * linearRed + 0.5363325363 * linearGreen + 0.0514459929 * linearBlue,
    1 / 3,
  ).toDouble();
  final m = math.pow(
    0.2119034982 * linearRed + 0.6806995451 * linearGreen + 0.1073969566 * linearBlue,
    1 / 3,
  ).toDouble();
  final s = math.pow(
    0.0883024619 * linearRed + 0.2817188376 * linearGreen + 0.6299787005 * linearBlue,
    1 / 3,
  ).toDouble();
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
}

ColorVec3 rgbToXyz(ColorVec3 rgb) {
  final r = rgb[0] / 255;
  final g = rgb[1] / 255;
  final b = rgb[2] / 255;
  return [
    r * 0.4124 + g * 0.3576 + b * 0.1805,
    r * 0.2126 + g * 0.7152 + b * 0.0722,
    r * 0.0193 + g * 0.1192 + b * 0.9505,
  ];
}

ColorVec3 xyzToRgb(ColorVec3 xyz) => [
  (xyz[0] * 3.2406 - xyz[1] * 1.5372 - xyz[2] * 0.4986) * 255,
  (-xyz[0] * 0.9689 + xyz[1] * 1.8758 + xyz[2] * 0.0415) * 255,
  (xyz[0] * 0.0557 - xyz[1] * 0.204 + xyz[2] * 1.057) * 255,
];

const double _d65x = 0.95047;
const double _d65y = 1.0;
const double _d65z = 1.0883;

double _fxyz(double t) => t > 0.008856 ? math.pow(t, 1 / 3).toDouble() : 7.787 * t + 16 / 116;

ColorVec3 xyzToLab(ColorVec3 xyz) => [
  116 * _fxyz(xyz[1] / _d65y) - 16,
  500 * (_fxyz(xyz[0] / _d65x) - _fxyz(xyz[1] / _d65y)),
  200 * (_fxyz(xyz[1] / _d65y) - _fxyz(xyz[2] / _d65z)),
];

ColorVec3 labToXyz(ColorVec3 lab) {
  const delta = 6 / 29;
  final fy = (lab[0] + 16) / 116;
  final fx = fy + lab[1] / 500;
  final fz = fy - lab[2] / 200;
  return [
    fx > delta
        ? _d65x * fx * fx * fx
        : (fx - 16 / 116) * 3 * delta * delta * _d65x,
    fy > delta
        ? _d65y * fy * fy * fy
        : (fy - 16 / 116) * 3 * delta * delta * _d65y,
    fz > delta
        ? _d65z * fz * fz * fz
        : (fz - 16 / 116) * 3 * delta * delta * _d65z,
  ];
}

ColorVec3 rgbToLab(ColorVec3 rgb) => xyzToLab(rgbToXyz(rgb));

ColorVec3 labToRgb(ColorVec3 lab) => xyzToRgb(labToXyz(lab));

double yToLStar(double y) => y <= 216 / 24389 ? y * (24389 / 27) : math.pow(y, 1 / 3).toDouble() * 116 - 16;

double _lStar(ColorVec3 rgb) {
  final y = 0.2126 * _channelToLinear(rgb[0] / 255) +
      0.7152 * _channelToLinear(rgb[1] / 255) +
      0.0722 * _channelToLinear(rgb[2] / 255);
  return yToLStar(y);
}

bool paletteRgbLStarIsDark(ColorVec3 rgb) => _lStar(rgb) <= 40;
bool paletteRgbLStarIsLight(ColorVec3 rgb) => _lStar(rgb) >= 60;
bool rgbLStarIsDark(ColorVec3 rgb) => _lStar(rgb) <= 50;

double _distanceSquared(ColorVec3 a, ColorVec3 b) {
  final dx = a[0] - b[0];
  final dy = a[1] - b[1];
  final dz = a[2] - b[2];
  return dx * dx + dy * dy + dz * dz;
}

// ── 随机源（对齐 kmeans.ts 的 mulberry32）──────────────────────────────

int _imul(int a, int b) => (a * b) & 0xffffffff;

int _u32(int x) => x & 0xffffffff;

typedef RandomSource = double Function();

RandomSource createRandom(int seed) {
  var state = seed & 0xffffffff;
  return () {
    state = _u32(state + 0x6d2b79f5);
    var t = state;
    t = _imul(t ^ (t >>> 15), t | 1);
    t = _u32(t ^ _u32(t + _imul(t ^ (t >>> 7), t | 61)));
    return ((t ^ (t >>> 14)) & 0xffffffff) / 4294967296;
  };
}

int seedFromHistogram(List<ColorCount> entries) {
  var hash = 0x811c9dc5;
  for (final entry in entries) {
    for (final value in [...entry.color, entry.count.toDouble()]) {
      hash ^= value.round() & 0xffff;
      hash = _imul(hash, 0x01000193) & 0xffffffff;
    }
  }
  return hash & 0xffffffff;
}

// ── K-Means（对齐 kmeans.ts）───────────────────────────────────────────

bool _isNotNearWhite(ColorVec3 color) =>
    color[0] <= 250 || color[1] <= 250 || color[2] <= 250;

List<ColorCount> _filterOrFallback(
  List<ColorCount> entries,
  bool Function(ColorCount) predicate,
) {
  final filtered = entries.where(predicate).toList();
  return filtered.isNotEmpty ? filtered : [...entries];
}

ColorVec3 _clampRgb(ColorVec3 color) => [
  color[0].clamp(0, 255).toDouble(),
  color[1].clamp(0, 255).toDouble(),
  color[2].clamp(0, 255).toDouble(),
];

List<ColorCount> _groupColors(List<ColorCount> entries) {
  final grouped = <String, ColorCount>{};
  for (final entry in entries) {
    final key = '${entry.color[0]},${entry.color[1]},${entry.color[2]}';
    final existing = grouped[key];
    if (existing != null) {
      existing.count += entry.count;
    } else {
      grouped[key] = ColorCount([...entry.color], entry.count);
    }
  }
  return grouped.values.toList();
}

List<ColorCount> _toLabEntries(List<ColorCount> entries) => [
  for (final e in entries) ColorCount(rgbToLab(e.color), e.count),
];

bool _colorsEqual(ColorVec3 a, ColorVec3 b) =>
    a[0] == b[0] && a[1] == b[1] && a[2] == b[2];

int _findNearestCenterIndex(ColorVec3 color, List<ColorVec3> centers) {
  var nearestIndex = 0;
  var minDist = double.infinity;
  for (var i = 0; i < centers.length; i++) {
    final dist = _distanceSquared(color, centers[i]);
    if (dist < minDist) {
      nearestIndex = i;
      minDist = dist;
    }
  }
  return nearestIndex;
}

ColorVec3 _findFarthestColor(List<ColorCount> entries, List<ColorVec3> centers) {
  var farthest = <double>[0, 0, 0];
  var maxDistance = double.negativeInfinity;
  for (final entry in entries) {
    var nearestDistance = double.infinity;
    for (final center in centers) {
      final dist = _distanceSquared(entry.color, center);
      if (dist < nearestDistance) nearestDistance = dist;
    }
    if (nearestDistance > maxDistance) {
      maxDistance = nearestDistance;
      farthest = entry.color;
    }
  }
  return farthest;
}

int _firstUnselected(int length, Set<int> selected) {
  for (var i = 0; i < length; i++) {
    if (!selected.contains(i)) return i;
  }
  return -1;
}

List<ColorVec3> _kMeansPlusPlusCenters(
  List<ColorCount> entries,
  int clusterCount,
  RandomSource random,
) {
  final firstIndex = (random() * entries.length).floor();
  final selectedIndices = <int>{firstIndex};
  final centers = <ColorVec3>[entries[firstIndex].color];
  for (var i = 1; i < clusterCount; i++) {
    var accumulated = 0.0;
    final accDistances = Float64List(entries.length);
    for (var vectorId = 0; vectorId < entries.length; vectorId++) {
      final target = entries[vectorId].color;
      var minDistanceSquared = _distanceSquared(centers[0], target);
      for (var clusterIdx = 1; clusterIdx < i; clusterIdx++) {
        final current = _distanceSquared(centers[clusterIdx], target);
        if (current < minDistanceSquared) minDistanceSquared = current;
      }
      accumulated += minDistanceSquared * entries[vectorId].count;
      accDistances[vectorId] = accumulated;
    }
    if (accumulated <= 2.220446049250313e-16) {
      final nextIndex = _firstUnselected(entries.length, selectedIndices);
      if (nextIndex < 0) break;
      selectedIndices.add(nextIndex);
      centers.add(entries[nextIndex].color);
      continue;
    }

    final targetPoint = random() * accumulated;
    for (var vectorId = 0; vectorId < entries.length; vectorId++) {
      if (!selectedIndices.contains(vectorId) && accDistances[vectorId] >= targetPoint) {
        selectedIndices.add(vectorId);
        centers.add(entries[vectorId].color);
        break;
      }
    }
    if (centers.length == i) {
      final nextIndex = _firstUnselected(entries.length, selectedIndices);
      if (nextIndex < 0) break;
      selectedIndices.add(nextIndex);
      centers.add(entries[nextIndex].color);
    }
  }
  return centers;
}

List<ColorVec3> _kMeansCluster(
  List<ColorCount> entries,
  int numClusters,
  bool useKMeansPP,
  RandomSource random,
) {
  final clusterCount = math.min(numClusters, entries.length);
  if (clusterCount <= 0) return [];

  List<ColorVec3> centers;
  if (useKMeansPP) {
    centers = _kMeansPlusPlusCenters(entries, clusterCount, random);
  } else {
    final shuffled = entries.map((entry) => [...entry.color]).toList();
    for (var i = shuffled.length - 1; i > 0; i--) {
      final j = (random() * (i + 1)).floor();
      final tmp = shuffled[i];
      shuffled[i] = shuffled[j];
      shuffled[j] = tmp;
    }
    centers = shuffled.sublist(0, clusterCount);
  }

  final assignments = Int32List(entries.length);
  var changed = true;
  var iterations = 0;
  while (changed && iterations < 250) {
    changed = false;
    iterations++;

    for (var i = 0; i < entries.length; i++) {
      assignments[i] = _findNearestCenterIndex(entries[i].color, centers);
    }

    for (var i = 0; i < clusterCount; i++) {
      var sumX = 0.0, sumY = 0.0, sumZ = 0.0;
      var weight = 0;
      for (var e = 0; e < entries.length; e++) {
        if (assignments[e] != i) continue;
        final entry = entries[e];
        sumX += entry.color[0] * entry.count;
        sumY += entry.color[1] * entry.count;
        sumZ += entry.color[2] * entry.count;
        weight += entry.count;
      }
      if (weight == 0) {
        centers[i] = _findFarthestColor(entries, centers);
        changed = true;
        continue;
      }
      final newCenter = <double>[sumX / weight, sumY / weight, sumZ / weight];
      if (!_colorsEqual(newCenter, centers[i])) {
        centers[i] = newCenter;
        changed = true;
      }
    }
  }
  return centers;
}

class ThemeColorResult {
  ThemeColorResult(this.color, this.colorIsDark);

  final ColorVec3 color;
  final bool colorIsDark;
}

ThemeColorResult createThemeColor(
  List<ColorCount> sourceColors, {
  bool ignoreWhite = false,
  bool toLab = false,
  RandomSource? random,
}) {
  var entries = [...sourceColors];
  if (ignoreWhite && entries.length > 1) {
    entries = _filterOrFallback(entries, (entry) => _isNotNearWhite(entry.color));
  }
  if (toLab) entries = _toLabEntries(entries);
  entries = _groupColors(entries);

  final rng = random ?? createRandom(seedFromHistogram(sourceColors));
  final centers = _kMeansCluster(entries, 1, false, rng);
  final first = centers.isNotEmpty ? centers[0] : <double>[0, 0, 0];
  final color = _clampRgb(toLab ? labToRgb(first) : first);
  return ThemeColorResult(color, rgbLStarIsDark(color));
}

class PaletteResult {
  PaletteResult(this.palette, this.paletteIsDark, this.themeColor);

  final List<ColorVec3> palette;
  final bool paletteIsDark;
  final ColorVec3 themeColor;
}

PaletteResult createKMeansPalette(
  List<ColorCount> sourceColors,
  int clusterCount,
  ThemeColorResult themeColor, {
  bool ignoreWhite = false,
  bool toLab = false,
  bool useKMeansPP = false,
  String intent = 'accent',
  RandomSource? random,
}) {
  var effectiveIgnoreWhite = ignoreWhite;
  var effectiveUseKMeansPP = useKMeansPP;
  if (sourceColors.length == 1) {
    effectiveIgnoreWhite = false;
    effectiveUseKMeansPP = false;
  }

  final colorIsDark = themeColor.colorIsDark;
  var entries = _filterOrFallback(sourceColors, (entry) {
    if (intent == 'dominant') {
      return !effectiveIgnoreWhite || _isNotNearWhite(entry.color);
    }
    if (colorIsDark) return paletteRgbLStarIsDark(entry.color);
    if (!effectiveIgnoreWhite) return paletteRgbLStarIsLight(entry.color);
    return paletteRgbLStarIsLight(entry.color) && _isNotNearWhite(entry.color);
  });
  if (toLab) entries = _toLabEntries(entries);
  entries = _groupColors(entries);

  final rng = random ?? createRandom(seedFromHistogram(sourceColors));
  final centers = _kMeansCluster(entries, clusterCount, effectiveUseKMeansPP, rng);
  final dominantColors = centers
      .map((center) => _clampRgb(toLab ? labToRgb(center) : center))
      .toList();

  final palette = <ColorVec3>[];
  for (var i = 0; i < clusterCount; i++) {
    palette.add(
      dominantColors.isNotEmpty
          ? [...dominantColors[i % dominantColors.length]]
          : <double>[0, 0, 0],
    );
  }
  return PaletteResult(palette, colorIsDark, themeColor.color);
}

// ── 八叉树量化（对齐 octtree.ts）───────────────────────────────────────

const int _maxColorDepth = 8;

class _PaletteEntry {
  _PaletteEntry(this.color, this.sampleCount);

  final ColorVec3 color;
  final int sampleCount;
}

class _OctreeNode {
  _OctreeNode(this.parentNode, this.indexInParent);

  late _OctreePaletteQuantizer owner;
  final _OctreeNode? parentNode;
  final int indexInParent;
  final List<_OctreeNode?> children = List<_OctreeNode?>.filled(8, null);
  int childCount = 0;
  int leafNodeCount = 0;
  int sampleCount = 0;
  double _redSum = 0;
  double _greenSum = 0;
  double _blueSum = 0;

  ColorVec3 get _averageColor => sampleCount == 0
      ? [0, 0, 0]
      : [_redSum / sampleCount, _greenSum / sampleCount, _blueSum / sampleCount];

  void addColor(int red, int green, int blue, int depth, int count) {
    sampleCount += count;
    _redSum += red * count;
    _greenSum += green * count;
    _blueSum += blue * count;

    if (depth == _maxColorDepth) {
      if (leafNodeCount == 0) leafNodeCount = 1;
      return;
    }

    final bitShift = 7 - depth;
    final childIndex = (((red >> bitShift) & 1) << 2) |
        (((green >> bitShift) & 1) << 1) |
        ((blue >> bitShift) & 1);
    var childNode = children[childIndex];
    if (childNode == null) {
      childNode = _OctreeNode(this, childIndex);
      childNode.owner = owner;
      children[childIndex] = childNode;
      childCount++;
      owner.registerNodeAtDepth(childNode, depth);
    }

    final previousLeafNodeCount = childNode.leafNodeCount;
    childNode.addColor(red, green, blue, depth + 1, count);
    leafNodeCount += childNode.leafNodeCount - previousLeafNodeCount;
  }

  void collectPaletteColors(List<_PaletteEntry> result) {
    if (leafNodeCount == 0) return;
    if (childCount == 0) {
      result.add(_PaletteEntry(_averageColor, sampleCount));
      return;
    }
    for (final child in children) {
      child?.collectPaletteColors(result);
    }
  }

  void mergeChildrenIntoThisNode() {
    if (childCount == 0 || leafNodeCount <= 1) return;

    final previousLeafNodeCount = leafNodeCount;
    for (var i = 0; i < children.length; i++) {
      children[i] = null;
    }
    childCount = 0;
    leafNodeCount = sampleCount > 0 ? 1 : 0;

    final leafReduction = previousLeafNodeCount - leafNodeCount;
    var parent = parentNode;
    while (parent != null) {
      parent.leafNodeCount -= leafReduction;
      parent = parent.parentNode;
    }
  }

  bool isAttachedToRoot() {
    var current = this;
    while (current.parentNode != null) {
      if (current.parentNode!.children[current.indexInParent] != current) {
        return false;
      }
      current = current.parentNode!;
    }
    return true;
  }
}

class _OctreePaletteQuantizer {
  _OctreePaletteQuantizer() {
    rootNode.owner = this;
  }

  final _OctreeNode rootNode = _OctreeNode(null, -1);
  final List<List<_OctreeNode>> nodesByDepth =
      List.generate(_maxColorDepth, (_) => <_OctreeNode>[]);

  void registerNodeAtDepth(_OctreeNode node, int depth) {
    nodesByDepth[depth].add(node);
  }

  void addColor(ColorVec3 color, int sampleCount) {
    if (sampleCount <= 0) return;
    rootNode.addColor(
      color[0].toInt() & 0xff,
      color[1].toInt() & 0xff,
      color[2].toInt() & 0xff,
      0,
      sampleCount,
    );
  }

  List<ColorVec3> getPalette(int maxColorCount) {
    if (maxColorCount <= 0 || rootNode.leafNodeCount == 0) return [];
    final paletteColors = <_PaletteEntry>[];
    rootNode.collectPaletteColors(paletteColors);
    if (paletteColors.length <= maxColorCount) {
      return paletteColors.map((entry) => entry.color).toList();
    }
    paletteColors.sort((left, right) {
      final byCount = right.sampleCount.compareTo(left.sampleCount);
      if (byCount != 0) return byCount;
      for (var i = 0; i < 3; i++) {
        final c = left.color[i].compareTo(right.color[i]);
        if (c != 0) return c;
      }
      return 0;
    });
    return paletteColors
        .take(math.min(maxColorCount, paletteColors.length))
        .map((entry) => entry.color)
        .toList();
  }

  void reduceToColorCount(int targetColorCount) {
    if (targetColorCount <= 0) return;
    var remainingLeafReduction = rootNode.leafNodeCount - targetColorCount;
    if (remainingLeafReduction <= 0) return;

    for (var depth = _maxColorDepth - 2;
        depth >= 0 && remainingLeafReduction > 0;
        depth--) {
      final nodesAtDepth = nodesByDepth[depth];
      nodesAtDepth.sort((left, right) {
        final byLeaf = left.leafNodeCount.compareTo(right.leafNodeCount);
        if (byLeaf != 0) return byLeaf;
        return left.sampleCount.compareTo(right.sampleCount);
      });
      for (var i = 0; i < nodesAtDepth.length && remainingLeafReduction > 0; i++) {
        final candidate = nodesAtDepth[i];
        if (candidate.childCount == 0) continue;
        final leafReduction = candidate.leafNodeCount - 1;
        if (leafReduction <= 0) continue;
        if (leafReduction > remainingLeafReduction) continue;
        remainingLeafReduction -= leafReduction;
        candidate.mergeChildrenIntoThisNode();
      }
    }

    while (rootNode.leafNodeCount > targetColorCount) {
      final candidate = _findBestMergeCandidate();
      if (candidate == null) break;
      candidate.mergeChildrenIntoThisNode();
    }
  }

  _OctreeNode? _findBestMergeCandidate() {
    _OctreeNode? bestCandidate;
    var bestLeafReduction = double.infinity;
    var bestSampleCount = double.infinity;
    for (var depth = _maxColorDepth - 2; depth >= 0; depth--) {
      for (final candidate in nodesByDepth[depth]) {
        if (!candidate.isAttachedToRoot()) continue;
        if (candidate.childCount == 0) continue;
        final leafReduction = candidate.leafNodeCount - 1;
        if (leafReduction <= 0) continue;
        if (leafReduction < bestLeafReduction ||
            (leafReduction == bestLeafReduction &&
                candidate.sampleCount < bestSampleCount)) {
          bestCandidate = candidate;
          bestLeafReduction = leafReduction.toDouble();
          bestSampleCount = candidate.sampleCount.toDouble();
        }
      }
    }
    return bestCandidate;
  }
}

PaletteResult createOctTreePalette(
  List<ColorCount> sourceColors,
  int clusterCount, {
  ThemeColorResult? themeColor,
  bool ignoreWhite = false,
  String intent = 'accent',
}) {
  final theme = themeColor ??
      createThemeColor(sourceColors, ignoreWhite: false, toLab: true);
  final quantizer = _OctreePaletteQuantizer();
  final effectiveIgnoreWhite = sourceColors.length == 1 ? false : ignoreWhite;

  final filteredEntries = sourceColors.where((entry) {
    final r = entry.color[0];
    final g = entry.color[1];
    final b = entry.color[2];
    if (effectiveIgnoreWhite && r > 250 && g > 250 && b > 250) return false;
    if (intent == 'dominant') return true;
    return theme.colorIsDark
        ? paletteRgbLStarIsDark(entry.color)
        : paletteRgbLStarIsLight(entry.color);
  }).toList();
  final entries = filteredEntries.isNotEmpty ? filteredEntries : sourceColors;

  for (final entry in entries) {
    quantizer.addColor(entry.color, entry.count);
  }
  quantizer.reduceToColorCount(clusterCount);
  final quantizeResult = quantizer.getPalette(clusterCount);

  final palette = <ColorVec3>[];
  if (quantizeResult.length < clusterCount) {
    for (var i = 0; i < clusterCount; i++) {
      palette.add(
        quantizeResult.isNotEmpty
            ? [...quantizeResult[i % quantizeResult.length]]
            : <double>[0, 0, 0],
      );
    }
  } else {
    palette.addAll(quantizeResult);
  }
  return PaletteResult(palette, theme.colorIsDark, theme.color);
}

// ── 自动择优（对齐 auto.ts）────────────────────────────────────────────

double _calculateSpatialDiversity(List<ColorVec3> palette) {
  if (palette.isEmpty) return 0;
  final labVectors = palette.map(rgbToLab).toList();
  var centroidL = 0.0, centroidA = 0.0, centroidB = 0.0;
  for (final lab in labVectors) {
    centroidL += lab[0];
    centroidA += lab[1];
    centroidB += lab[2];
  }
  centroidL /= labVectors.length;
  centroidA /= labVectors.length;
  centroidB /= labVectors.length;
  var sumSquaredDistances = 0.0;
  for (final lab in labVectors) {
    final dl = lab[0] - centroidL;
    final da = lab[1] - centroidA;
    final db = lab[2] - centroidB;
    sumSquaredDistances += dl * dl + da * da + db * db;
  }
  return sumSquaredDistances / labVectors.length;
}

int _countDistinctColors(List<ColorVec3> palette) =>
    palette.map((color) => color.join(',')).toSet().length;

PaletteResult createAutoPalette(
  List<ColorCount> sourceColors,
  int clusterCount, {
  bool ignoreWhite = false,
  bool toLab = false,
  bool useKMeansPP = false,
  String intent = 'accent',
}) {
  final random = createRandom(seedFromHistogram(sourceColors));
  final themeColor = createThemeColor(
    sourceColors,
    ignoreWhite: ignoreWhite,
    toLab: toLab,
    random: random,
  );
  final kmeansResult = createKMeansPalette(
    sourceColors,
    clusterCount,
    themeColor,
    ignoreWhite: ignoreWhite,
    toLab: toLab,
    useKMeansPP: useKMeansPP,
    intent: intent,
    random: random,
  );
  final octTreeResult = createOctTreePalette(
    sourceColors,
    clusterCount,
    themeColor: themeColor,
    ignoreWhite: ignoreWhite,
    intent: intent,
  );

  final kMeansDistinct = _countDistinctColors(kmeansResult.palette);
  final octTreeDistinct = _countDistinctColors(octTreeResult.palette);
  if (kMeansDistinct != octTreeDistinct) {
    return kMeansDistinct > octTreeDistinct ? kmeansResult : octTreeResult;
  }

  final kMeansDiversity = _calculateSpatialDiversity(kmeansResult.palette);
  final octTreeDiversity = _calculateSpatialDiversity(octTreeResult.palette);
  if (intent == 'dominant' || kmeansResult.paletteIsDark) {
    return kMeansDiversity >= octTreeDiversity ? kmeansResult : octTreeResult;
  }
  return kMeansDiversity <= octTreeDiversity || octTreeDiversity == 0
      ? kmeansResult
      : octTreeResult;
}

// ── 流沙入口 ───────────────────────────────────────────────────────────

/// 按算法从直方图取 4 色（`intent = dominant`，对齐上游 Titanium）。
PaletteResult createTitaniumPalette(
  List<ColorCount> entries,
  String algorithm,
) {
  final clusterCount = kTitaniumColorCount;
  if (entries.isEmpty) {
    return PaletteResult(
      List.generate(clusterCount, (_) => <double>[0, 0, 0]),
      true,
      <double>[0, 0, 0],
    );
  }
  switch (algorithm) {
    case kPaletteAlgorithmKMeans:
      final theme = createThemeColor(entries);
      return createKMeansPalette(
        entries,
        clusterCount,
        theme,
        intent: 'dominant',
      );
    case kPaletteAlgorithmOctTree:
      final theme = createThemeColor(entries, toLab: true);
      return createOctTreePalette(
        entries,
        clusterCount,
        themeColor: theme,
        intent: 'dominant',
      );
    default:
      return createAutoPalette(
        entries,
        clusterCount,
        intent: 'dominant',
      );
  }
}

/// 默认配色（sRGB 0..1）→ OkLab 12 个浮点（4 个 vec3）。
List<double> titaniumDefaultOkLab() {
  final out = <double>[];
  for (final color in kTitaniumDefaultColors) {
    out.addAll(srgbToOkLab(color));
  }
  return out;
}

/// 把 4 色 sRGB（0..255）调色板按给定顺序转为 OkLab 12 个浮点。
List<double> titaniumPaletteToOkLab(
  List<ColorVec3> palette,
  List<int> order,
) {
  final out = <double>[];
  for (var i = 0; i < kTitaniumColorCount; i++) {
    final rgb = palette[order[i]];
    out.addAll(
      srgbToOkLab([rgb[0] / 255, rgb[1] / 255, rgb[2] / 255]),
    );
  }
  return out;
}
