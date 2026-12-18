import 'package:atelier_studio/core/keyboard/keycodes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final v5 = KeycodeTable(5);
  final v6 = KeycodeTable(6);

  test('基本キーは版によらず同じ', () {
    for (final t in [v5, v6]) {
      expect(t.describe(0x04).text, 'A');
      expect(t.describe(0x29).qmkId, 'KC_ESCAPE');
      expect(t.describe(0x01).qmkId, 'KC_TRNS');
      expect(t.describe(0xA9).qmkId, 'KC_VOLU');
    }
  });

  test('レイヤーキーは版ごとの番号で読む（vial-gui keycodes_v5 / v6）', () {
    expect(v6.describe(0x5221).qmkId, 'MO(1)');
    expect(v5.describe(0x5101).qmkId, 'MO(1)');
    expect(v6.describe(0x5262).qmkId, 'TG(2)');
    expect(v5.describe(0x5302).qmkId, 'TG(2)');
    // 版を取り違えると別物になる
    expect(v5.describe(0x5221).qmkId, isNot('MO(1)'));
    // TO は ON_PRESS ビット付き（any_keycode.py の TO()）
    expect(v6.describe(0x5213).qmkId, 'TO(3)');
  });

  test('ピッカーのレイヤーキーの番号', () {
    final mo1v6 = v6.layerKeycodes(4).firstWhere((e) => e.qmkId == 'MO(1)');
    final mo1v5 = v5.layerKeycodes(4).firstWhere((e) => e.qmkId == 'MO(1)');
    expect(mo1v6.code, 0x5221);
    expect(mo1v5.code, 0x5101);
    expect(v6.layerKeycodes(2).where((e) => e.qmkId.startsWith('MO')).length, 2);
  });

  test('QK_BOOT の番号', () {
    expect(v6.qkBoot, 0x7C00);
    expect(v5.qkBoot, 0x5C00);
    // ピッカーには出さない
    expect(v6.pickerEntries(4).any((e) => e.code == v6.qkBoot), isFalse);
  });

  test('修飾キー付き・Mod-Tap・Layer-Tap', () {
    expect(v6.describe(0x0204).qmkId, 'LS(KC_A)');
    expect(v6.describe(0x2104).qmkId, 'MT(LC, KC_A)');
    expect(v5.describe(0x6104).qmkId, 'MT(LC, KC_A)');
    expect(v6.describe(0x412C).qmkId, 'LT1(KC_SPACE)');
  });

  test('知らない値は 16 進で、known=false（壊さず表示だけ）', () {
    final l = v6.describe(0x7E00);
    expect(l.known, isFalse);
    expect(l.text, '0x7E00');
    expect(v6.describe(0x5703).known, isFalse); // Tap Dance
  });
}
