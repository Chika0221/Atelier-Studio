import 'dart:math' as math;
import 'dart:ui';

import '../ipc/messages.dart';

/// 画面に描くキー1個（レイアウトオプションの寄せを済ませた位置）。単位は KLE の 1u。
class PlacedKey {
  const PlacedKey(this.key, this.x, this.y);

  final LayoutKey key;
  final double x;
  final double y;

  int get row => key.row;
  int get col => key.col;
  double get w => key.w;
  double get h => key.h;

  /// 回転の中心（寄せた分も動かす）。
  Offset get pivot => Offset(key.rx + (x - key.x), key.ry + (y - key.y));

  /// 回転後の外接矩形。
  Rect get bounds {
    final rect = Rect.fromLTWH(x, y, w, h);
    if (key.r == 0) return rect;
    final a = key.r * math.pi / 180;
    final c = math.cos(a), s = math.sin(a);
    final p = pivot;
    final corners = [rect.topLeft, rect.topRight, rect.bottomLeft, rect.bottomRight].map((o) {
      final d = o - p;
      return Offset(p.dx + d.dx * c - d.dy * s, p.dy + d.dx * s + d.dy * c);
    }).toList();
    final xs = corners.map((o) => o.dx), ys = corners.map((o) => o.dy);
    return Rect.fromLTRB(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max));
  }
}

/// 配列図のうち、今のレイアウトオプションで見えるキーを並べる。
///
/// vial-gui `widgets/keyboard_widget.py` の `place_widgets` と同じ考え方:
/// - オプションに属さないキーはそのまま
/// - オプションに属するキーは、選ばれた選択肢のものだけ描き、その選択肢のキー群の左上を
///   選択肢 0 のキー群の左上に揃える（KLE では選択肢ごとに離れた場所に描かれていることが多い）
/// - 最後に、全体の左上が (0, 0) になるようにずらす
List<PlacedKey> placeKeys(KeyboardLayout layout) {
  final common = <PlacedKey>[];
  final optional = layout.keys.where((k) => k.layoutIndex != null).toList();

  for (final k in layout.keys.where((k) => k.layoutIndex == null)) {
    common.add(PlacedKey(k, k.x, k.y));
  }

  // 各 (index, option) のキー群の左上
  final minX = <(int, int), double>{};
  final minY = <(int, int), double>{};
  for (final k in optional) {
    final id = (k.layoutIndex!, k.layoutOption!);
    final b = PlacedKey(k, k.x, k.y).bounds;
    minX[id] = math.min(minX[id] ?? double.infinity, b.left);
    minY[id] = math.min(minY[id] ?? double.infinity, b.top);
  }

  final placed = [...common];
  for (final k in optional) {
    final idx = k.layoutIndex!, opt = k.layoutOption!;
    final choice = idx < layout.choices.length ? layout.choices[idx] : 0;
    if (opt != choice) continue;
    final dx = (minX[(idx, opt)] ?? 0) - (minX[(idx, 0)] ?? minX[(idx, opt)] ?? 0);
    final dy = (minY[(idx, opt)] ?? 0) - (minY[(idx, 0)] ?? minY[(idx, opt)] ?? 0);
    placed.add(PlacedKey(k, k.x - dx, k.y - dy));
  }

  if (placed.isEmpty) return placed;
  final top = placed.map((p) => p.bounds.top).reduce(math.min);
  final left = placed.map((p) => p.bounds.left).reduce(math.min);
  return [for (final p in placed) PlacedKey(p.key, p.x - left, p.y - top)];
}

/// 並べたキー全体の大きさ（1u 単位）。
Size layoutSize(List<PlacedKey> keys) {
  if (keys.isEmpty) return Size.zero;
  final r = keys.map((k) => k.bounds).reduce((a, b) => a.expandToInclude(b));
  return Size(r.right, r.bottom);
}
