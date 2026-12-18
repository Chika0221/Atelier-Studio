/// キーコード ↔ 表示名。
///
/// 番号の根拠は vial-gui の `keycodes/keycodes_v5.py` / `keycodes_v6.py`（`kc` の表）と
/// `any_keycode.py`（`MO()` などの組み立て方）。
///
/// - 基本キー（0x00〜0xFF のうち下の表にあるもの）は v5 / v6 で同じ番号
/// - レイヤーキー・Mod-Tap・`QK_BOOT` などは版で番号が違う → [KeycodeTable] が版ごとに解く
/// - 選べるのは「基本キー・修飾キー・メディア・レイヤーキー（MO / TG / TT / OSL / DF）」まで。
///   それ以外（Tap Dance・マクロ・未知の値など）は表示だけして、壊さない（上位仕様 6.3）
///
/// `MODL` / `MODR` などの Atelier 固有キーコードは、ファームの定義が決まってから足す（未決 E）。
///
/// 表示名の `＼`（全角）は、日本語フォント（Kosugi Maru）で半角 `\` が `¥` に見えるのを避けるため。
library;

/// 選択肢の分類（ピッカーのタブ）。
enum KeycodeCategory {
  basic('基本'),
  modifier('修飾'),
  function('ファンクション'),
  navigation('移動・編集'),
  numpad('テンキー'),
  media('メディア'),
  international('国際'),
  layer('レイヤー'),
  special('特殊');

  const KeycodeCategory(this.label);
  final String label;
}

/// キーコード1つ。
class KeycodeEntry {
  const KeycodeEntry(this.code, this.qmkId, this.label, this.category, {this.description});

  final int code;

  /// QMK の名前（`KC_A` など）。検索とツールチップに使う。
  final String qmkId;

  /// キーキャップに出す短い名前。改行で2段にできる。
  final String label;
  final KeycodeCategory category;
  final String? description;
}

const _b = KeycodeCategory.basic;
const _m = KeycodeCategory.modifier;
const _f = KeycodeCategory.function;
const _n = KeycodeCategory.navigation;
const _p = KeycodeCategory.numpad;
const _md = KeycodeCategory.media;
const _i = KeycodeCategory.international;
const _s = KeycodeCategory.special;

/// v5 / v6 共通の基本キー（vial-gui の表で両版の番号が一致するもの）。
const List<KeycodeEntry> basicKeycodes = [
  KeycodeEntry(0x00, 'KC_NO', '', _s, description: '何もしない'),
  KeycodeEntry(0x01, 'KC_TRNS', '▽', _s, description: '透過（下のレイヤーのキーを使う）'),
  // 英字
  KeycodeEntry(0x04, 'KC_A', 'A', _b), KeycodeEntry(0x05, 'KC_B', 'B', _b),
  KeycodeEntry(0x06, 'KC_C', 'C', _b), KeycodeEntry(0x07, 'KC_D', 'D', _b),
  KeycodeEntry(0x08, 'KC_E', 'E', _b), KeycodeEntry(0x09, 'KC_F', 'F', _b),
  KeycodeEntry(0x0A, 'KC_G', 'G', _b), KeycodeEntry(0x0B, 'KC_H', 'H', _b),
  KeycodeEntry(0x0C, 'KC_I', 'I', _b), KeycodeEntry(0x0D, 'KC_J', 'J', _b),
  KeycodeEntry(0x0E, 'KC_K', 'K', _b), KeycodeEntry(0x0F, 'KC_L', 'L', _b),
  KeycodeEntry(0x10, 'KC_M', 'M', _b), KeycodeEntry(0x11, 'KC_N', 'N', _b),
  KeycodeEntry(0x12, 'KC_O', 'O', _b), KeycodeEntry(0x13, 'KC_P', 'P', _b),
  KeycodeEntry(0x14, 'KC_Q', 'Q', _b), KeycodeEntry(0x15, 'KC_R', 'R', _b),
  KeycodeEntry(0x16, 'KC_S', 'S', _b), KeycodeEntry(0x17, 'KC_T', 'T', _b),
  KeycodeEntry(0x18, 'KC_U', 'U', _b), KeycodeEntry(0x19, 'KC_V', 'V', _b),
  KeycodeEntry(0x1A, 'KC_W', 'W', _b), KeycodeEntry(0x1B, 'KC_X', 'X', _b),
  KeycodeEntry(0x1C, 'KC_Y', 'Y', _b), KeycodeEntry(0x1D, 'KC_Z', 'Z', _b),
  // 数字
  KeycodeEntry(0x1E, 'KC_1', '!\n1', _b), KeycodeEntry(0x1F, 'KC_2', '@\n2', _b),
  KeycodeEntry(0x20, 'KC_3', '#\n3', _b), KeycodeEntry(0x21, 'KC_4', '\$\n4', _b),
  KeycodeEntry(0x22, 'KC_5', '%\n5', _b), KeycodeEntry(0x23, 'KC_6', '^\n6', _b),
  KeycodeEntry(0x24, 'KC_7', '&\n7', _b), KeycodeEntry(0x25, 'KC_8', '*\n8', _b),
  KeycodeEntry(0x26, 'KC_9', '(\n9', _b), KeycodeEntry(0x27, 'KC_0', ')\n0', _b),
  // 制御・記号
  KeycodeEntry(0x28, 'KC_ENTER', 'Enter', _b), KeycodeEntry(0x29, 'KC_ESCAPE', 'Esc', _b),
  KeycodeEntry(0x2A, 'KC_BSPACE', 'Bksp', _b), KeycodeEntry(0x2B, 'KC_TAB', 'Tab', _b),
  KeycodeEntry(0x2C, 'KC_SPACE', 'Space', _b), KeycodeEntry(0x2D, 'KC_MINUS', '_\n-', _b),
  KeycodeEntry(0x2E, 'KC_EQUAL', '+\n=', _b), KeycodeEntry(0x2F, 'KC_LBRACKET', '{\n[', _b),
  KeycodeEntry(0x30, 'KC_RBRACKET', '}\n]', _b), KeycodeEntry(0x31, 'KC_BSLASH', '|\n＼', _b),
  KeycodeEntry(0x33, 'KC_SCOLON', ':\n;', _b), KeycodeEntry(0x34, 'KC_QUOTE', '"\n\'', _b),
  KeycodeEntry(0x35, 'KC_GRAVE', '~\n`', _b), KeycodeEntry(0x36, 'KC_COMMA', '<\n,', _b),
  KeycodeEntry(0x37, 'KC_DOT', '>\n.', _b), KeycodeEntry(0x38, 'KC_SLASH', '?\n/', _b),
  KeycodeEntry(0x39, 'KC_CAPSLOCK', 'Caps', _b), KeycodeEntry(0x65, 'KC_APPLICATION', 'Menu', _b),
  // ファンクション
  KeycodeEntry(0x3A, 'KC_F1', 'F1', _f), KeycodeEntry(0x3B, 'KC_F2', 'F2', _f),
  KeycodeEntry(0x3C, 'KC_F3', 'F3', _f), KeycodeEntry(0x3D, 'KC_F4', 'F4', _f),
  KeycodeEntry(0x3E, 'KC_F5', 'F5', _f), KeycodeEntry(0x3F, 'KC_F6', 'F6', _f),
  KeycodeEntry(0x40, 'KC_F7', 'F7', _f), KeycodeEntry(0x41, 'KC_F8', 'F8', _f),
  KeycodeEntry(0x42, 'KC_F9', 'F9', _f), KeycodeEntry(0x43, 'KC_F10', 'F10', _f),
  KeycodeEntry(0x44, 'KC_F11', 'F11', _f), KeycodeEntry(0x45, 'KC_F12', 'F12', _f),
  KeycodeEntry(0x68, 'KC_F13', 'F13', _f), KeycodeEntry(0x69, 'KC_F14', 'F14', _f),
  KeycodeEntry(0x6A, 'KC_F15', 'F15', _f), KeycodeEntry(0x6B, 'KC_F16', 'F16', _f),
  KeycodeEntry(0x6C, 'KC_F17', 'F17', _f), KeycodeEntry(0x6D, 'KC_F18', 'F18', _f),
  KeycodeEntry(0x6E, 'KC_F19', 'F19', _f), KeycodeEntry(0x6F, 'KC_F20', 'F20', _f),
  KeycodeEntry(0x70, 'KC_F21', 'F21', _f), KeycodeEntry(0x71, 'KC_F22', 'F22', _f),
  KeycodeEntry(0x72, 'KC_F23', 'F23', _f), KeycodeEntry(0x73, 'KC_F24', 'F24', _f),
  // 移動・編集
  KeycodeEntry(0x46, 'KC_PSCREEN', 'PrtSc', _n), KeycodeEntry(0x47, 'KC_SCROLLLOCK', 'ScrLk', _n),
  KeycodeEntry(0x48, 'KC_PAUSE', 'Pause', _n), KeycodeEntry(0x49, 'KC_INSERT', 'Ins', _n),
  KeycodeEntry(0x4A, 'KC_HOME', 'Home', _n), KeycodeEntry(0x4B, 'KC_PGUP', 'PgUp', _n),
  KeycodeEntry(0x4C, 'KC_DELETE', 'Del', _n), KeycodeEntry(0x4D, 'KC_END', 'End', _n),
  KeycodeEntry(0x4E, 'KC_PGDOWN', 'PgDn', _n), KeycodeEntry(0x4F, 'KC_RIGHT', '→', _n),
  KeycodeEntry(0x50, 'KC_LEFT', '←', _n), KeycodeEntry(0x51, 'KC_DOWN', '↓', _n),
  KeycodeEntry(0x52, 'KC_UP', '↑', _n),
  KeycodeEntry(0x7A, 'KC_UNDO', 'Undo', _n), KeycodeEntry(0x7B, 'KC_CUT', 'Cut', _n),
  KeycodeEntry(0x7C, 'KC_COPY', 'Copy', _n), KeycodeEntry(0x7D, 'KC_PSTE', 'Paste', _n),
  KeycodeEntry(0x7E, 'KC_FIND', 'Find', _n),
  // テンキー
  KeycodeEntry(0x53, 'KC_NUMLOCK', 'Num\nLock', _p), KeycodeEntry(0x54, 'KC_KP_SLASH', '/', _p),
  KeycodeEntry(0x55, 'KC_KP_ASTERISK', '*', _p), KeycodeEntry(0x56, 'KC_KP_MINUS', '-', _p),
  KeycodeEntry(0x57, 'KC_KP_PLUS', '+', _p), KeycodeEntry(0x58, 'KC_KP_ENTER', 'Num\nEnter', _p),
  KeycodeEntry(0x59, 'KC_KP_1', 'Num\n1', _p), KeycodeEntry(0x5A, 'KC_KP_2', 'Num\n2', _p),
  KeycodeEntry(0x5B, 'KC_KP_3', 'Num\n3', _p), KeycodeEntry(0x5C, 'KC_KP_4', 'Num\n4', _p),
  KeycodeEntry(0x5D, 'KC_KP_5', 'Num\n5', _p), KeycodeEntry(0x5E, 'KC_KP_6', 'Num\n6', _p),
  KeycodeEntry(0x5F, 'KC_KP_7', 'Num\n7', _p), KeycodeEntry(0x60, 'KC_KP_8', 'Num\n8', _p),
  KeycodeEntry(0x61, 'KC_KP_9', 'Num\n9', _p), KeycodeEntry(0x62, 'KC_KP_0', 'Num\n0', _p),
  KeycodeEntry(0x63, 'KC_KP_DOT', 'Num\n.', _p), KeycodeEntry(0x67, 'KC_KP_EQUAL', 'Num\n=', _p),
  KeycodeEntry(0x85, 'KC_KP_COMMA', 'Num\n,', _p),
  // 国際（日本語配列を含む）
  KeycodeEntry(0x32, 'KC_NONUS_HASH', '~\n#', _i), KeycodeEntry(0x64, 'KC_NONUS_BSLASH', '|\n＼', _i),
  KeycodeEntry(0x87, 'KC_RO', 'ろ\n＼', _i), KeycodeEntry(0x88, 'KC_KANA', 'かな', _i),
  KeycodeEntry(0x89, 'KC_JYEN', '¥', _i), KeycodeEntry(0x8A, 'KC_HENK', '変換', _i),
  KeycodeEntry(0x8B, 'KC_MHEN', '無変換', _i), KeycodeEntry(0x90, 'KC_LANG1', 'かな\n(Mac)', _i),
  KeycodeEntry(0x91, 'KC_LANG2', '英数\n(Mac)', _i),
  // メディア・システム
  KeycodeEntry(0xA5, 'KC_PWR', 'Power', _md), KeycodeEntry(0xA6, 'KC_SLEP', 'Sleep', _md),
  KeycodeEntry(0xA7, 'KC_WAKE', 'Wake', _md), KeycodeEntry(0xA8, 'KC_MUTE', 'Mute', _md),
  KeycodeEntry(0xA9, 'KC_VOLU', 'Vol+', _md), KeycodeEntry(0xAA, 'KC_VOLD', 'Vol-', _md),
  KeycodeEntry(0xAB, 'KC_MNXT', 'Next', _md), KeycodeEntry(0xAC, 'KC_MPRV', 'Prev', _md),
  KeycodeEntry(0xAD, 'KC_MSTP', 'Stop', _md), KeycodeEntry(0xAE, 'KC_MPLY', 'Play', _md),
  KeycodeEntry(0xAF, 'KC_MSEL', 'Media\nSel', _md), KeycodeEntry(0xB0, 'KC_EJCT', 'Eject', _md),
  KeycodeEntry(0xB1, 'KC_MAIL', 'Mail', _md), KeycodeEntry(0xB2, 'KC_CALC', 'Calc', _md),
  KeycodeEntry(0xB3, 'KC_MYCM', 'My PC', _md), KeycodeEntry(0xB4, 'KC_WSCH', 'Web\nSearch', _md),
  KeycodeEntry(0xB5, 'KC_WHOM', 'Web\nHome', _md), KeycodeEntry(0xB6, 'KC_WBAK', 'Web\nBack', _md),
  KeycodeEntry(0xB7, 'KC_WFWD', 'Web\nFwd', _md), KeycodeEntry(0xB8, 'KC_WSTP', 'Web\nStop', _md),
  KeycodeEntry(0xB9, 'KC_WREF', 'Web\nRefr', _md), KeycodeEntry(0xBA, 'KC_WFAV', 'Web\nFav', _md),
  KeycodeEntry(0xBB, 'KC_MFFD', 'FF', _md), KeycodeEntry(0xBC, 'KC_MRWD', 'Rew', _md),
  KeycodeEntry(0xBD, 'KC_BRIU', 'Bri+', _md), KeycodeEntry(0xBE, 'KC_BRID', 'Bri-', _md),
  // 修飾キー
  KeycodeEntry(0xE0, 'KC_LCTRL', 'LCtrl', _m), KeycodeEntry(0xE1, 'KC_LSHIFT', 'LShift', _m),
  KeycodeEntry(0xE2, 'KC_LALT', 'LAlt', _m), KeycodeEntry(0xE3, 'KC_LGUI', 'LGui', _m),
  KeycodeEntry(0xE4, 'KC_RCTRL', 'RCtrl', _m), KeycodeEntry(0xE5, 'KC_RSHIFT', 'RShift', _m),
  KeycodeEntry(0xE6, 'KC_RALT', 'RAlt', _m), KeycodeEntry(0xE7, 'KC_RGUI', 'RGui', _m),
];

/// 版ごとに番号が違うキーコードの基点（vial-gui `keycodes_v5.py` / `keycodes_v6.py`）。
class _VersionBases {
  const _VersionBases({
    required this.momentary,
    required this.defLayer,
    required this.toggle,
    required this.oneShotLayer,
    required this.layerTapToggle,
    required this.to,
    required this.modTap,
    required this.boot,
  });

  final int momentary; // QK_MOMENTARY
  final int defLayer; // QK_DEF_LAYER
  final int toggle; // QK_TOGGLE_LAYER
  final int oneShotLayer; // QK_ONE_SHOT_LAYER
  final int layerTapToggle; // QK_LAYER_TAP_TOGGLE
  final int to; // QK_TO
  final int modTap; // QK_MOD_TAP
  final int boot; // QK_BOOT
}

const _v5 = _VersionBases(
  momentary: 0x5100,
  defLayer: 0x5200,
  toggle: 0x5300,
  oneShotLayer: 0x5400,
  layerTapToggle: 0x5800,
  to: 0x5000,
  modTap: 0x6000,
  boot: 0x5C00,
);

const _v6 = _VersionBases(
  momentary: 0x5220,
  defLayer: 0x5240,
  toggle: 0x5260,
  oneShotLayer: 0x5280,
  layerTapToggle: 0x52C0,
  to: 0x5200,
  modTap: 0x2000,
  boot: 0x7C00,
);

/// 共通（v5 / v6 で同じ）。
const int _qkLayerTap = 0x4000; // LT(layer, kc) = 0x4000 | layer << 8 | kc
const int _qkTapDance = 0x5700;

/// キーキャップに出す表示。
class KeycodeLabel {
  const KeycodeLabel(this.text, {this.known = true, this.qmkId});

  final String text;

  /// このアプリが意味を知っているキーコードか。`false` は「読み取り専用で表示だけ」（6.3 原則3）。
  final bool known;
  final String? qmkId;
}

/// キーコード表（版ごと）。
class KeycodeTable {
  KeycodeTable(this.version) : _bases = version >= 6 ? _v6 : _v5;

  /// 5 / 6（ipc.md §4.5 `keycode_version`）。
  final int version;
  final _VersionBases _bases;

  static final Map<int, KeycodeEntry> _basicByCode = {for (final e in basicKeycodes) e.code: e};

  /// ブートローダーへ入るキー。デーモンが書き込みを拒否する。
  int get qkBoot => _bases.boot;

  /// レイヤーキーの選択肢（`layers` 枚分）。
  List<KeycodeEntry> layerKeycodes(int layers) {
    const l = KeycodeCategory.layer;
    final n = layers.clamp(0, 16);
    return [
      for (var i = 0; i < n; i++)
        KeycodeEntry(_bases.momentary | i, 'MO($i)', 'MO\n$i', l, description: '押している間だけレイヤー $i'),
      for (var i = 0; i < n; i++)
        KeycodeEntry(_bases.toggle | i, 'TG($i)', 'TG\n$i', l, description: 'レイヤー $i をオン / オフ'),
      for (var i = 0; i < n; i++)
        KeycodeEntry(
          _bases.layerTapToggle | i,
          'TT($i)',
          'TT\n$i',
          l,
          description: '普段は MO、連打でレイヤー $i に固定',
        ),
      for (var i = 0; i < n; i++)
        KeycodeEntry(_bases.oneShotLayer | i, 'OSL($i)', 'OSL\n$i', l, description: '次の1打だけレイヤー $i'),
      for (var i = 0; i < n; i++)
        KeycodeEntry(_bases.defLayer | i, 'DF($i)', 'DF\n$i', l, description: '基本レイヤーを $i にする'),
    ];
  }

  /// ピッカーに出す全選択肢。
  List<KeycodeEntry> pickerEntries(int layers) => [...basicKeycodes, ...layerKeycodes(layers)];

  /// 表示名を作る。知らない値は 16 進で出し、`known: false` にする。
  KeycodeLabel describe(int code) {
    final basic = _basicByCode[code];
    if (basic != null) return KeycodeLabel(basic.label, qmkId: basic.qmkId);

    final b = _bases;
    // レイヤーキー（下位5ビットがレイヤー番号）
    final layerFns = <(int, String)>[
      (b.momentary, 'MO'),
      (b.toggle, 'TG'),
      (b.layerTapToggle, 'TT'),
      (b.oneShotLayer, 'OSL'),
      (b.defLayer, 'DF'),
      (b.to, 'TO'),
    ];
    for (final (base, name) in layerFns) {
      if (code & ~0x1F == base) {
        // TO は ON_PRESS のビット（0x10）が入るので下位4ビットだけ読む（any_keycode.py の TO()）
        final layer = name == 'TO' ? code & 0xF : code & 0x1F;
        return KeycodeLabel('$name\n$layer', qmkId: '$name($layer)');
      }
    }

    if (code == b.boot) return const KeycodeLabel('Boot', qmkId: 'QK_BOOT');

    // LT(layer, kc)
    if (code & 0xF000 == _qkLayerTap) {
      final l = (code >> 8) & 0xF;
      final inner = _basicByCode[code & 0xFF];
      if (inner != null) {
        return KeycodeLabel('LT$l\n${inner.label.split('\n').last}', qmkId: 'LT$l(${inner.qmkId})');
      }
    }

    // Mod-Tap: MT(mod, kc)
    if (code & 0xE000 == b.modTap) {
      final mod = (code >> 8) & 0x1F;
      final inner = _basicByCode[code & 0xFF];
      if (inner != null) {
        return KeycodeLabel(
          '${_modName(mod)}_T\n${inner.label.split('\n').last}',
          qmkId: 'MT(${_modName(mod)}, ${inner.qmkId})',
        );
      }
    }

    // 修飾キー付き: LSFT(kc) など（0x0100〜0x1FFF、両版共通）
    if (code >= 0x0100 && code <= 0x1FFF) {
      final mod = (code >> 8) & 0x1F;
      final inner = _basicByCode[code & 0xFF];
      if (inner != null) {
        return KeycodeLabel(
          '${_modName(mod)}+\n${inner.label.split('\n').last}',
          qmkId: '${_modName(mod)}(${inner.qmkId})',
        );
      }
    }

    if (code & 0xFF00 == _qkTapDance) {
      return KeycodeLabel('TD\n${code & 0xFF}', known: false, qmkId: 'TD(${code & 0xFF})');
    }

    return KeycodeLabel(formatKeycode(code), known: false);
  }

  /// 検索・ツールチップ用の名前。
  String qmkName(int code) => describe(code).qmkId ?? formatKeycode(code);
}

/// QMK の 5 ビットの修飾キー（bit4 = 右手側）。
String _modName(int mod) {
  final right = mod & 0x10 != 0;
  final names = <String>[
    if (mod & 0x01 != 0) 'C',
    if (mod & 0x02 != 0) 'S',
    if (mod & 0x04 != 0) 'A',
    if (mod & 0x08 != 0) 'G',
  ];
  return '${right ? 'R' : 'L'}${names.join()}';
}

/// `0x0029` の形。
String formatKeycode(int code) => '0x${code.toRadixString(16).toUpperCase().padLeft(4, '0')}';
