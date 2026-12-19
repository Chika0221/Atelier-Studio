// 下書き（KeymapDraft）の計算: base と同値で消える・Undo / Redo・載せ直し・［適用］に渡す形。
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/features/keymap/keymap_draft.dart';
import 'package:flutter_test/flutter_test.dart';

/// 2 レイヤー × 1 行 × 3 列。(0, 2) は配列図に無い。
KeymapData _base([List<int> layer0 = const [0x04, 0x05, 0x06]]) => KeymapData(
  layers: 2,
  rows: 1,
  cols: 3,
  keycodeVersion: 6,
  layout: const KeyboardLayout(
    keys: [LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1), LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1)],
    labels: [],
    choices: [],
  ),
  keymap: [
    [layer0],
    [
      [0x01, 0x01, 0x01],
    ],
  ],
);

const DraftKey _a = (layer: 0, row: 0, col: 0);
const DraftKey _b = (layer: 0, row: 0, col: 1);
const DraftKey _l1 = (layer: 1, row: 0, col: 0);

void main() {
  test('置いた値を表示し、base と同じ値に戻すと下書きから消える', () {
    final d0 = KeymapDraft(_base());
    expect(d0.isEmpty, isTrue);

    final d1 = d0.edit(_a, 0x29);
    expect(d1.count, 1);
    expect(d1.valueAt(0, 0, 0), 0x29);
    expect(d1.isPending(0, 0, 0), isTrue);
    expect(d1.isPending(0, 0, 1), isFalse);
    expect(d1.valueAt(0, 0, 1), 0x05);

    final d2 = d1.edit(_a, 0x04);
    expect(d2.isEmpty, isTrue);
    expect(d2.canUndo, isTrue, reason: '戻したのも1操作');
  });

  test('表示中と同じ値・配列図に無いキーは操作にならない', () {
    final d0 = KeymapDraft(_base());
    expect(identical(d0.edit(_a, 0x04), d0), isTrue);
    expect(identical(d0.edit((layer: 0, row: 0, col: 2), 0x29), d0), isTrue);
    expect(identical(d0.edit((layer: 2, row: 0, col: 0), 0x29), d0), isTrue);
    expect(d0.canUndo, isFalse);
  });

  test('Undo / Redo は1操作ずつ。新しい編集で Redo 側は捨てる', () {
    final d = KeymapDraft(_base()).edit(_a, 0x29).edit(_b, 0x2A).edit(_a, 0x2B);
    expect(d.valueAt(0, 0, 0), 0x2B);

    final u1 = d.undo()!;
    expect(u1.valueAt(0, 0, 0), 0x29);
    expect(u1.valueAt(0, 0, 1), 0x2A);
    final u2 = u1.undo()!;
    expect(u2.isPending(0, 0, 1), isFalse);
    final u3 = u2.undo()!;
    expect(u3.isEmpty, isTrue);
    expect(u3.undo(), isNull, reason: '尽きたら null（適用済みの履歴へ続けるフック）');

    final r1 = u3.redo()!.redo()!;
    expect(r1.valueAt(0, 0, 1), 0x2A);
    expect(r1.canRedo, isTrue);

    final branched = r1.edit(_l1, 0x29);
    expect(branched.canRedo, isFalse);
    expect(branched.redo(), isNull);
  });

  test('discard は下書きと Undo / Redo を消す', () {
    final d = KeymapDraft(_base()).edit(_a, 0x29).discard();
    expect(d.isEmpty, isTrue);
    expect(d.canUndo, isFalse);
  });

  test('toChanges は位置順で、expected は base の値', () {
    final d = KeymapDraft(_base()).edit(_l1, 0x29).edit(_b, 0x2A).edit(_a, 0x2B);
    final c = d.toChanges();
    expect(
      [for (final x in c) (x.layer, x.row, x.col, x.keycode, x.expected)],
      [(0, 0, 0, 0x2B, 0x04), (0, 0, 1, 0x2A, 0x05), (1, 0, 0, 0x29, 0x01)],
    );
  });

  group('rebase', () {
    test('下書きしていないキーが変わっても黙って載せ直す', () {
      final d = KeymapDraft(_base()).edit(_a, 0x29);
      final r = d.rebase(_base([0x04, 0x07, 0x06]));
      expect(r.conflicts, isEmpty);
      expect(r.draft.valueAt(0, 0, 0), 0x29);
      expect(r.draft.valueAt(0, 0, 1), 0x07);
    });

    test('新しい base が下書きと同じ値になったキーは消える（衝突ではない）', () {
      final d = KeymapDraft(_base()).edit(_a, 0x29).edit(_b, 0x2A);
      final r = d.rebase(_base([0x29, 0x05, 0x06]));
      expect(r.conflicts, isEmpty);
      expect(r.draft.isPending(0, 0, 0), isFalse);
      expect(r.draft.isPending(0, 0, 1), isTrue);
      expect(r.draft.toChanges().single.expected, 0x05);
    });

    test('下書きしたキーの base が外で別の値に変わったら聞く', () {
      final d = KeymapDraft(_base()).edit(_a, 0x29);
      final r = d.rebase(_base([0x07, 0x05, 0x06]));
      expect(r.conflicts.length, 1);
      final c = r.conflicts.single;
      expect((c.key, c.draft, c.oldBase, c.newBase), (_a, 0x29, 0x04, 0x07));
      // 答えるまでは下書きを残す。expected は新しい base になる
      expect(r.draft.valueAt(0, 0, 0), 0x29);
      expect(r.draft.toChanges().single.expected, 0x07);

      final keep = r.draft.resolve([_a], keepDraft: true);
      expect(keep.valueAt(0, 0, 0), 0x29);
      final device = r.draft.resolve([_a], keepDraft: false);
      expect(device.isEmpty, isTrue);
      expect(device.valueAt(0, 0, 0), 0x07);
    });

    test('detectConflicts: false なら聞かずに載せ直す（自分の［適用］の途中失敗）', () {
      final d = KeymapDraft(_base()).edit(_a, 0x29).edit(_b, 0x2A);
      // (0,0) は書けた。(0,1) は読み直しで別の値になっていた
      final r = d.rebase(_base([0x29, 0x00, 0x06]), detectConflicts: false);
      expect(r.conflicts, isEmpty);
      expect(r.draft.isPending(0, 0, 0), isFalse);
      expect(r.draft.valueAt(0, 0, 1), 0x2A);
    });

    test('Undo / Redo は残り、戻したときに base と同じ値は消える', () {
      final d = KeymapDraft(_base()).edit(_a, 0x29).edit(_b, 0x2A);
      final r = d.rebase(_base([0x04, 0x2A, 0x06])).draft; // (0,1) は外で同じ値に
      expect(r.count, 1);
      final u = r.undo()!; // (0,1) を置く前 = (0,0) だけ
      expect(u.count, 1);
      expect(u.valueAt(0, 0, 0), 0x29);
      final r2 = u.redo()!; // (0,1) は base と同じなので下書きに出ない
      expect(r2.count, 1);
      expect(r2.valueAt(0, 0, 1), 0x2A);
    });

    test('配列図から消えた・範囲外になったキーは捨てる', () {
      final d = KeymapDraft(_base()).edit(_l1, 0x29);
      final oneLayer = KeymapData(
        layers: 1,
        rows: 1,
        cols: 3,
        keycodeVersion: 6,
        layout: _base().layout,
        keymap: const [
          [
            [0x04, 0x05, 0x06],
          ],
        ],
      );
      final r = d.rebase(oneLayer);
      expect(r.draft.isEmpty, isTrue);
      expect(r.conflicts, isEmpty);
    });
  });
}
