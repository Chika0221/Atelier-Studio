// キーマップの YAML（CLI と同じ形）の読み書きと、レイヤーの複製・入れ替えの計算。
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/features/keymap/keymap_draft.dart';
import 'package:atelier_studio/features/keymap/keymap_yaml.dart';
import 'package:flutter_test/flutter_test.dart';

/// CLI のテスト（`atelier-cli/src/yaml.rs`）と同じ、2 レイヤー × 1 行 × 3 列。
/// layer0 = A, 0x7E40（名前の無いキー）, MO(1)。
KeymapData _km({int version = 6, List<int>? layer0, List<int>? layer1, List<LayoutKey>? keys}) => KeymapData(
  layers: 2,
  rows: 1,
  cols: 3,
  keycodeVersion: version,
  layout: KeyboardLayout(
    keys:
        keys ??
        const [
          LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
          LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
          LayoutKey(row: 0, col: 2, x: 2, y: 0, w: 1, h: 1),
        ],
    labels: const [],
    choices: const [],
  ),
  keymap: [
    [
      layer0 ?? [0x04, 0x7E40, version >= 6 ? 0x5221 : 0x5101],
    ],
    [
      layer1 ?? [0x01, 0x01, 0x01],
    ],
  ],
  revision: '9f3c2a1e5b7d4c80',
);

DraftKey _k(int layer, int col) => (layer: layer, row: 0, col: col);

/// 読み込んだ値のうち、実機と違うもの。
Map<DraftKey, int> _diff(String text, KeymapData km) => KeymapDraft(km).editAll(parseKeymapYaml(text, km)).entries;

/// `atelier keymap export` の出力そのまま（上の実機の場合）。
const _cliOutput = '''
# atelier keymap export の出力。キーの座標は R<row>C<col>（0 始まりのマトリクス座標）。
# 書き換えたキーだけが apply で書かれます。知らないキーコードは "0x7E40" のような 16 進のまま残してください。
revision: 9f3c2a1e5b7d4c80
layers:
  - index: 0
    keys:
      R0C0: KC_A
      R0C1: "0x7E40"
      R0C2: MO(1)
  - index: 1
    keys:
      R0C0: KC_TRNS
      R0C1: KC_TRNS
      R0C2: KC_TRNS
''';

void main() {
  test('CLI の出力例を読める。書き出しは CLI と同じ本体になる', () {
    expect(parseKeymapYaml(_cliOutput, _km()), hasLength(6));
    expect(_diff(_cliOutput, _km()), isEmpty);

    String body(String s) => s.split('\n').where((l) => !l.startsWith('#') && !l.startsWith('revision')).join('\n');
    expect(body(exportKeymapYaml(_km())), body(_cliOutput));
    expect(exportKeymapYaml(_km()), contains('revision: "9f3c2a1e5b7d4c80"'));
  });

  test('書き出して読み込むと差分が無い（V5 / V6、全部の番号の種類）', () {
    for (final version in [5, 6]) {
      final codes = [
        for (var i = 0; i <= 0xFF; i++) i,
        0x5000, 0x5010, 0x5101, 0x5200, 0x5220, 0x5221, 0x5240, 0x5260, 0x5280, 0x52C0, 0x5300, 0x5400, 0x5800, //
        0x5C00, 0x5C01, 0x5C03, 0x7C00, 0x7C01, 0x7C03, 0x7E40, 0xFFFF,
      ];
      for (final code in codes) {
        expect(parseKeycodeName(version, keycodeName(version, code)), code, reason: 'v$version $code');
      }
      final km = _km(version: version, layer1: [0xA8, 0x87, 0x68]);
      expect(_diff(exportKeymapYaml(km), km), isEmpty);
    }
  });

  test('版で番号が違うキーは、名前を通して今の版の番号になる', () {
    expect(keycodeName(6, 0x5221), 'MO(1)');
    expect(keycodeName(5, 0x5101), 'MO(1)');
    expect(keycodeName(6, 0x7C00), 'QK_BOOT');
    expect(keycodeName(5, 0x5C00), 'QK_BOOT');
    expect(keycodeName(6, 0xA8), 'KC_MUTE');
    // v6 で書き出したファイルを v5 のキーボードに読み込む
    expect(_diff(exportKeymapYaml(_km()), _km(version: 5)), isEmpty);
  });

  test('CLI と同じ書き方を受け付ける。書いていないキーは触らない', () {
    const text =
        'layers:\n  - index: 0\n    name: base\n    keys:\n      r0c0: kc_b\n      R0C2: f\n'
        '  - index: 1\n    keys:\n      R0C1: 0x7E40\n      R0C2: 41\n';
    expect(_diff(text, _km()), {_k(0, 0): 0x05, _k(0, 2): 0x09, _k(1, 1): 0x7E40, _k(1, 2): 41});
    expect(parseKeymapYaml('revision: other\nlayers:\n  - index: 1\n', _km()), isEmpty);
  });

  test('レイアウトオプションで同じ座標が並んでも、書き出しは1回。CLI の重複した行も読める', () {
    final km = _km(
      keys: const [
        LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1, layoutIndex: 0, layoutOption: 0),
        LayoutKey(row: 0, col: 0, x: 0, y: 1, w: 2, h: 1, layoutIndex: 0, layoutOption: 1),
      ],
    );
    expect('R0C0'.allMatches(exportKeymapYaml(km)), hasLength(2)); // 2 レイヤーぶん
    const cli =
        'layers:\n  - index: 0\n    keys:\n      R0C0: KC_B\n      R0C0: KC_B\n'
        '  - index: 1\n    keys:\n      R0C0: KC_B\n';
    expect(_diff(cli, km), {_k(0, 0): 0x05, _k(1, 0): 0x05});
    const different = 'layers:\n  - index: 0\n    keys:\n      R0C0: KC_B\n      R0C0: KC_C\n';
    expect(() => parseKeymapYaml(different, km), throwsA(isA<KeymapYamlException>()));
  });

  test('おかしいファイルは、場所と理由を日本語で返す', () {
    String error(String text) {
      try {
        parseKeymapYaml(text, _km());
      } on KeymapYamlException catch (e) {
        return e.message;
      }
      fail('エラーにならなかった: $text');
    }

    String keys(String line) => 'layers:\n  - index: 0\n    keys:\n      $line\n';
    expect(error('layers: ['), startsWith('YAML として読めません'));
    expect(error('a: 1'), contains('layers'));
    expect(error(''), contains('layers'));
    expect(error('layers:\n  - keys: {}\n'), contains('index'));
    expect(error('layers:\n  - index: 5\n'), contains('レイヤー 5 はありません'));
    expect(error('layers:\n  - index: 0\n  - index: 0\n'), contains('2回'));
    expect(error(keys('R9C9: KC_A')), allOf(contains('レイヤー 0'), contains('R9C9'), contains('配列図に無い')));
    expect(error(keys('X: KC_A')), contains('読めません'));
    expect(error(keys('R0C0: KC_NOPE')), allOf(contains('レイヤー 0 R0C0'), contains('知らないキーコード')));
    expect(error(keys('R0C0: TO(99)')), contains('0〜31'));
    expect(error(keys('R0C0: 70000')), contains('R0C0'));
    expect(error(keys('R0C0: -1')), contains('R0C0'));
    expect(error(keys('R0C0: QK_BOOT')), contains('QK_BOOT は書き込めません'));
    expect(error('layers:\n  - index: 0\n    keys: 3\n'), contains('keys'));
  });

  group('レイヤーの複製・入れ替え', () {
    final km = _km(layer0: [0x04, 0x05, 0x06], layer1: [0x07, 0x08, 0x09]);

    test('下書き込みの表示値をコピーする。何キー変わっても Undo 1回で戻る', () {
      final edited = KeymapDraft(km).edit(_k(0, 0), 0x29);
      final copied = edited.editAll(edited.copyLayerValues(0, 1).values);
      expect([for (var c = 0; c < 3; c++) copied.valueAt(1, 0, c)], [0x29, 0x05, 0x06]);
      expect(copied.undo()!.entries, edited.entries);
    });

    test('入れ替えは両方を交換し、Undo 1回で戻る。同じ内容なら何もしない', () {
      final draft = KeymapDraft(km);
      final swapped = draft.editAll(draft.swapLayerValues(0, 1).values);
      expect(swapped.count, 6);
      expect([for (var c = 0; c < 3; c++) swapped.valueAt(0, 0, c)], [0x07, 0x08, 0x09]);
      expect([for (var c = 0; c < 3; c++) swapped.valueAt(1, 0, c)], [0x04, 0x05, 0x06]);
      expect(swapped.undo()!.isEmpty, isTrue);
      expect(identical(draft.editAll(const {}), draft), isTrue);
    });

    test('QK_BOOT が移る位置は変えない（入れ替えは両方とも）', () {
      final boot = KeymapDraft(_km(layer0: [0x7C00, 0x05, 0x06], layer1: [0x07, 0x08, 0x09]));
      final copy = boot.copyLayerValues(0, 1);
      expect(copy.skippedBoot, 1);
      expect(copy.values.keys, isNot(contains(_k(1, 0))));
      final swap = boot.swapLayerValues(0, 1);
      expect(swap.skippedBoot, 1);
      expect(boot.editAll(swap.values).isPending(0, 0, 0), isFalse);
      // QK_BOOT の上に別の値を置くのはできる
      expect(boot.copyLayerValues(1, 0).values[_k(0, 0)], 0x07);
    });
  });
}
