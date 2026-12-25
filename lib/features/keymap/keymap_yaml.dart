/// キーマップの YAML（上位仕様 7.7.4 の `km.yaml`）。CLI の `atelier keymap export` / `apply` と同じ形・同じ名前。
///
/// 正は CLI 側（`daemon/crates/atelier-cli/src/yaml.rs` と `atelier-core/src/keycode_names.rs`）。
/// 名前の表は画面の表示用（`keycodes.dart`）とは別で、CLI が読める名前だけを持つ。
///
/// ```yaml
/// revision: 9f3c2a1e5b7d4c80
/// layers:
///   - index: 0
///     keys:
///       R1C4: KC_F             # R<row>C<col> は 0 始まりのマトリクス座標
///       R2C1: "0x7E40"         # 名前の無いキーコードは 16 進
/// ```
library;

import 'package:yaml/yaml.dart';

import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';
import 'keymap_draft.dart';

/// 読み込めなかった理由（画面に出す文）。
class KeymapYamlException implements Exception {
  const KeymapYamlException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 基本キーの名前（`KC_` を除く）。英字・数字・F1〜F12 は規則で作る。
const Map<int, String> _basicNames = {
  0x00: 'NO', 0x01: 'TRNS', 0x28: 'ENT', 0x29: 'ESC', 0x2A: 'BSPC', 0x2B: 'TAB', 0x2C: 'SPC', //
  0x2D: 'MINS', 0x2E: 'EQL', 0x2F: 'LBRC', 0x30: 'RBRC', 0x31: 'BSLS', 0x33: 'SCLN', 0x34: 'QUOT',
  0x35: 'GRV', 0x36: 'COMM', 0x37: 'DOT', 0x38: 'SLSH', 0x39: 'CAPS', 0x46: 'PSCR', 0x47: 'SCRL',
  0x48: 'PAUS', 0x49: 'INS', 0x4A: 'HOME', 0x4B: 'PGUP', 0x4C: 'DEL', 0x4D: 'END', 0x4E: 'PGDN',
  0x4F: 'RGHT', 0x50: 'LEFT', 0x51: 'DOWN', 0x52: 'UP', 0x65: 'APP',
  0xE0: 'LCTL', 0xE1: 'LSFT', 0xE2: 'LALT', 0xE3: 'LGUI', 0xE4: 'RCTL', 0xE5: 'RSFT', 0xE6: 'RALT', 0xE7: 'RGUI',
};

/// メディア・システムキーは画面の表と同じ名前（`KC_MUTE` など）。
final Map<int, String> _names = {
  ..._basicNames,
  for (final e in basicKeycodes)
    if (e.category == KeycodeCategory.media) e.code: e.qmkId.substring(3),
  for (var i = 0; i < 26; i++) 0x04 + i: String.fromCharCode(0x41 + i),
  for (var i = 1; i <= 9; i++) 0x1E + i - 1: '$i',
  0x27: '0',
  for (var i = 1; i <= 12; i++) 0x3A + i - 1: 'F$i',
};

final Map<String, int> _codes = {for (final e in _names.entries) e.value: e.key};

const _layerOps = ['TO', 'MO', 'DF', 'TG', 'OSL', 'TT'];
const _layerWidth = 0x20;

/// `TO(0)` などの番号。版（[version]）で違う。
int _layerBase(int version, String op) {
  final v6 = version >= 6;
  return switch (op) {
    'TO' => v6 ? 0x5200 : 0x5000,
    'MO' => v6 ? 0x5220 : 0x5100,
    'DF' => v6 ? 0x5240 : 0x5200,
    'TG' => v6 ? 0x5260 : 0x5300,
    'OSL' => v6 ? 0x5280 : 0x5400,
    _ => v6 ? 0x52C0 : 0x5800, // TT
  };
}

Map<int, String> _dangerous(int version) {
  final boot = KeycodeTable(version).qkBoot;
  return {boot: 'QK_BOOT', boot + 1: 'QK_REBOOT', boot + 3: 'QK_CLEAR_EEPROM'};
}

/// キーコードの名前。名前の無い番号は `0x7E40` の形。
String keycodeName(int version, int code) {
  final danger = _dangerous(version)[code];
  if (danger != null) return danger;
  for (final op in _layerOps) {
    final layer = code - _layerBase(version, op);
    if (layer >= 0 && layer < _layerWidth) return '$op($layer)';
  }
  final name = _names[code];
  return name == null ? formatKeycode(code) : 'KC_$name';
}

/// 名前（または `0x....` / 10 進の数）からキーコードを求める。大文字小文字は問わない。
/// 読めなければ [KeymapYamlException]。
int parseKeycodeName(int version, String text) {
  final t = text.trim();
  if (t.isEmpty) throw const KeymapYamlException('キーコードが空です');
  final upper = t.toUpperCase();
  if (upper.startsWith('0X')) {
    final hex = upper.substring(2);
    final v = RegExp(r'^[0-9A-F]+$').hasMatch(hex) ? int.tryParse(hex, radix: 16) : null;
    if (v == null || v > 0xFFFF) throw KeymapYamlException('16 進として読めません: $t');
    return v;
  }
  if (RegExp(r'^\d+$').hasMatch(upper)) {
    final v = int.tryParse(upper);
    if (v == null || v > 0xFFFF) throw KeymapYamlException('0〜65535 の範囲外です: $t');
    return v;
  }
  for (final e in _dangerous(version).entries) {
    if (e.value == upper) return e.key;
  }
  final open = upper.indexOf('(');
  if (open >= 0 && upper.endsWith(')')) {
    final op = upper.substring(0, open);
    if (_layerOps.contains(op)) {
      final layer = int.tryParse(upper.substring(open + 1, upper.length - 1).trim());
      if (layer == null || layer < 0 || layer >= _layerWidth) throw KeymapYamlException('レイヤー番号は 0〜31 です: $t');
      return _layerBase(version, op) + layer;
    }
  }
  final code = _codes[upper.startsWith('KC_') ? upper.substring(3) : upper];
  if (code == null) throw KeymapYamlException('知らないキーコードです: $t（`0x1234` のように 16 進でも書けます）');
  return code;
}

/// 実機の内容 [data] を YAML にする（配列図にあるキーだけ）。
String exportKeymapYaml(KeymapData data) {
  final out = StringBuffer()
    ..writeln('# Atelier Studio で書き出したキーマップ。キーの座標は R<row>C<col>（0 始まりのマトリクス座標）。')
    ..writeln('# 書き換えたキーだけが読み込まれます。知らないキーコードは "0x7E40" のような 16 進のまま残してください。');
  if (data.revision case final revision?) out.writeln('revision: "$revision"');
  out.writeln('layers:');
  // レイアウトオプションの違いで同じ座標が配列図に何度も出る。YAML のキーは重複できないので1回だけ書く
  final positions = {
    for (final k in data.layout.keys)
      if (k.row < data.rows && k.col < data.cols) (k.row, k.col),
  };
  for (var layer = 0; layer < data.layers; layer++) {
    out
      ..writeln('  - index: $layer')
      ..writeln('    keys:');
    for (final (row, col) in positions) {
      final name = keycodeName(data.keycodeVersion, data.keycodeAt(layer, row, col));
      // 0x… は数値と読まれないように引用する
      final value = name.startsWith('0x') ? '"$name"' : name;
      out.writeln('      R${row}C$col: $value');
    }
  }
  return out.toString();
}

final _positionLine = RegExp(r'^\s+[Rr]\d+[Cc]\d+\s*:');

/// CLI の `export` は、レイアウトオプションのあるキーボードだと同じ行を2回書くことがある。
/// Dart の YAML は重複キーを拒むので、同じレイヤー内の**まったく同じ行**だけを空行にする（行番号は保つ）。
String _dropRepeatedLines(String text) {
  final seen = <String>{};
  return text
      .split('\n')
      .map((line) {
        if (_positionLine.hasMatch(line)) return seen.add(line.trimRight()) ? line : '';
        final t = line.trim();
        if (t.isNotEmpty && !t.startsWith('#')) seen.clear();
        return line;
      })
      .join('\n');
}

Object? _load(String text) {
  try {
    return loadYaml(_dropRepeatedLines(text));
  } on YamlException catch (e) {
    final line = e.span == null ? '' : '（${e.span!.start.line + 1} 行目）';
    throw KeymapYamlException('YAML として読めません$line: ${e.message}');
  } catch (_) {
    throw const KeymapYamlException('YAML として読めません');
  }
}

/// YAML に書かれたキーの値を返す（書かれていないレイヤー・キーは含まない）。
///
/// [base] は今の実機。座標・レイヤー・キー名のどれかがおかしければ、何も返さず [KeymapYamlException]。
/// `revision` は確かめない（下書きは今の実機が土台で、［適用］のときに照合されるため）。
Map<DraftKey, int> parseKeymapYaml(String text, KeymapData base) {
  final doc = _load(text);
  if (doc is! Map || doc['layers'] is! List) {
    throw const KeymapYamlException('`layers:` の一覧がありません。キーマップのファイルではないかもしれません');
  }
  final version = base.keycodeVersion;
  final boot = KeycodeTable(version).qkBoot;
  final positions = {
    for (final k in base.layout.keys)
      if (k.row < base.rows && k.col < base.cols) (k.row, k.col),
  };
  final seenLayers = <int>{};
  final out = <DraftKey, int>{};
  for (final (i, layer) in (doc['layers'] as List).indexed) {
    final index = layer is Map ? layer['index'] : null;
    if (layer is! Map || index is! int) {
      throw KeymapYamlException('`layers` の ${i + 1} 番目に `index:`（レイヤー番号）がありません');
    }
    if (index < 0 || index >= base.layers) {
      throw KeymapYamlException('レイヤー $index はありません（このキーボードは ${base.layers} レイヤー: 0〜${base.layers - 1}）');
    }
    if (!seenLayers.add(index)) throw KeymapYamlException('レイヤー $index が2回書かれています');
    final keys = layer['keys'];
    if (keys == null) continue;
    if (keys is! Map) throw KeymapYamlException('レイヤー $index: `keys:` は `R1C4: KC_F` の形で書きます');
    for (final MapEntry(key: position, :value) in keys.entries) {
      final m = RegExp(r'^R(\d+)C(\d+)$').firstMatch('$position'.trim().toUpperCase());
      final row = int.tryParse(m?[1] ?? ''), col = int.tryParse(m?[2] ?? '');
      if (row == null || col == null) {
        throw KeymapYamlException('レイヤー $index: キーの座標 `$position` を読めません（`R1C4` の形で書きます）');
      }
      if (!positions.contains((row, col))) {
        throw KeymapYamlException('レイヤー $index: $position は配列図に無いキーです（書き出したファイルにある座標だけ使えます）');
      }
      final where = 'レイヤー $index $position';
      final int code;
      if (value is String) {
        try {
          code = parseKeycodeName(version, value);
        } on KeymapYamlException catch (e) {
          throw KeymapYamlException('$where: ${e.message}');
        }
      } else if (value is int && value >= 0 && value <= 0xFFFF) {
        code = value;
      } else {
        throw KeymapYamlException('$where: `$value` はキーコードではありません（`KC_F` か 0〜65535）');
      }
      final target = (layer: index, row: row, col: col);
      if (out[target] case final other? when other != code) {
        throw KeymapYamlException('$where: 同じキーに違う値が2回書かれています');
      }
      if (code == boot && base.keycodeAt(index, row, col) != boot) {
        throw KeymapYamlException('$where: QK_BOOT は書き込めません');
      }
      out[target] = code;
    }
  }
  return out;
}
