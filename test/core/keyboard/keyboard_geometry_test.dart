import 'dart:ui';

import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/core/keyboard/keyboard_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  LayoutKey k(int row, int col, double x, double y, {double w = 1, int? idx, int? opt}) =>
      LayoutKey(row: row, col: col, x: x, y: y, w: w, h: 1, layoutIndex: idx, layoutOption: opt);

  test('選ばれた選択肢のキーだけを、選択肢 0 の位置に寄せて描く', () {
    final layout = KeyboardLayout(
      keys: [
        k(0, 0, 0, 0),
        k(0, 1, 1, 0),
        // オプション 0: 2u の1キー / オプション 1: 1u ×2（KLE では離れた場所に描かれている）
        k(1, 0, 0, 1, w: 2, idx: 0, opt: 0),
        k(1, 0, 0, 3, idx: 0, opt: 1),
        k(1, 1, 1, 3, idx: 0, opt: 1),
      ],
      labels: const [LayoutLabel(name: 'Split', options: [])],
      choices: const [1],
    );
    final placed = placeKeys(layout);
    expect(placed.length, 4);
    final split = placed.where((p) => p.row == 1).toList();
    expect(split.map((p) => (p.x, p.y)), [(0.0, 1.0), (1.0, 1.0)]);
    expect(layoutSize(placed), const Size(2, 2));
  });

  test('全体の左上を (0, 0) に揃える', () {
    final layout = KeyboardLayout(keys: [k(0, 0, 2, 1.5)], labels: const [], choices: const []);
    final p = placeKeys(layout).single;
    expect((p.x, p.y), (0.0, 0.0));
  });

  test('回転したキーの外接矩形', () {
    const key = LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1, r: 90, rx: 0, ry: 0);
    final b = const PlacedKey(key, 0, 0).bounds;
    expect(b.left, closeTo(-1, 1e-9));
    expect(b.right, closeTo(0, 1e-9));
    expect(b.top, closeTo(0, 1e-9));
    expect(b.bottom, closeTo(1, 1e-9));
  });
}
