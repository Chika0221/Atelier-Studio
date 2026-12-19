/// IPC のメッセージ（要求・応答・イベント）と、デーモンから受け取る型。
///
/// 形の正は `protocol/ipc.md`。変更は ipc.md → fixtures → Rust（atelier-ipc）→ ここ、の順。
/// 未知のキーは無視する（前方互換）。`toJson` は値が null のキーを書かない（fixtures と同じ形）。
library;

/// このクライアントが話すプロトコルのバージョン（ipc.md 冒頭）。
const int ipcProtocolVersion = 1;

// ---------------------------------------------------------------------------
// 要求・応答・エラー
// ---------------------------------------------------------------------------

/// 要求（GUI → デーモン）。
class IpcRequest {
  const IpcRequest({required this.id, required this.method, this.params = const {}});

  final int id;
  final String method;
  final Map<String, Object?> params;

  factory IpcRequest.fromJson(Map<String, Object?> json) => IpcRequest(
    id: json['id'] as int,
    method: json['method'] as String,
    params: (json['params'] as Map).cast<String, Object?>(),
  );

  Map<String, Object?> toJson() => {'id': id, 'method': method, 'params': params};
}

/// エラー（ipc.md §6）。`code` は未知の値もそのまま持つ。
class IpcError implements Exception {
  const IpcError(this.code, this.message, [this.data]);

  final String code;
  final String message;

  /// 任意の補足（2026-12-19 追加）。中身は要求ごと（§4.7 の [ApplyConflictData] / [ApplyPartialData]）。
  final Map<String, Object?>? data;

  static const unauthorized = 'unauthorized';
  static const versionMismatch = 'version_mismatch';
  static const unknownMethod = 'unknown_method';
  static const invalidParams = 'invalid_params';
  static const vialModeActive = 'vial_mode_active';
  static const notConnected = 'not_connected';
  static const deviceError = 'device_error';
  static const conflict = 'conflict';
  static const forbiddenKeycode = 'forbidden_keycode';
  static const verifyFailed = 'verify_failed';
  static const internal = 'internal';

  factory IpcError.fromJson(Map<String, Object?> json) {
    final data = json['data'];
    return IpcError(
      json['code'] as String,
      json['message'] as String? ?? '',
      data is Map ? data.cast<String, Object?>() : null,
    );
  }

  Map<String, Object?> toJson() => {'code': code, 'message': message, if (data != null) 'data': data};

  @override
  String toString() => 'IpcError($code): $message';
}

/// 応答（デーモン → GUI）。`result` と `error` のどちらか一方を持つ。
class IpcResponse {
  const IpcResponse.ok(this.id, Object this.result) : error = null;
  const IpcResponse.err(this.id, IpcError this.error) : result = null;

  final int id;
  final Object? result;
  final IpcError? error;

  factory IpcResponse.fromJson(Map<String, Object?> json) {
    final id = json['id'] as int;
    final error = json['error'];
    if (error is Map) return IpcResponse.err(id, IpcError.fromJson(error.cast()));
    return IpcResponse.ok(id, json['result'] as Object);
  }

  Map<String, Object?> toJson() => {'id': id, if (error != null) 'error': error!.toJson() else 'result': result};
}

/// 1 行のメッセージが要求・応答・イベントのどれか（ipc.md §2）。
enum IpcMessageKind { request, response, event, unknown }

IpcMessageKind classifyMessage(Map<String, Object?> json) {
  if (json.containsKey('event')) return IpcMessageKind.event;
  if (json.containsKey('id') && json.containsKey('method')) return IpcMessageKind.request;
  if (json.containsKey('id') && (json.containsKey('result') || json.containsKey('error'))) {
    return IpcMessageKind.response;
  }
  return IpcMessageKind.unknown;
}

// ---------------------------------------------------------------------------
// params / result の型
// ---------------------------------------------------------------------------

Map<String, Object?> _map(Object? v) => (v as Map).cast<String, Object?>();

/// §4.1 `hello` の params。
class HelloParams {
  const HelloParams({required this.token, required this.protocolVersion, required this.client});
  final String token;
  final int protocolVersion;
  final String client;

  factory HelloParams.fromJson(Map<String, Object?> j) => HelloParams(
    token: j['token'] as String,
    protocolVersion: j['protocol_version'] as int,
    client: j['client'] as String,
  );
  Map<String, Object?> toJson() => {'token': token, 'protocol_version': protocolVersion, 'client': client};
}

/// §4.1 `hello` の result。
class HelloResult {
  const HelloResult({required this.protocolVersion, required this.daemonVersion});
  final int protocolVersion;
  final String daemonVersion;

  factory HelloResult.fromJson(Map<String, Object?> j) =>
      HelloResult(protocolVersion: j['protocol_version'] as int, daemonVersion: j['daemon_version'] as String);
  Map<String, Object?> toJson() => {'protocol_version': protocolVersion, 'daemon_version': daemonVersion};
}

/// §4.2 Check。
class Check {
  const Check({required this.status, this.code, this.message});
  final String status; // ok / error / not_applicable
  final String? code;
  final String? message;

  bool get isOk => status == 'ok';
  bool get isError => status == 'error';

  factory Check.fromJson(Map<String, Object?> j) =>
      Check(status: j['status'] as String, code: j['code'] as String?, message: j['message'] as String?);
  Map<String, Object?> toJson() => {
    'status': status,
    if (code != null) 'code': code,
    if (message != null) 'message': message,
  };
}

/// §4.2 `diagnostics.get` の result。
class Diagnostics {
  const Diagnostics({required this.hid, required this.audio, required this.udev});
  final Check hid;
  final Check audio;
  final Check udev;

  factory Diagnostics.fromJson(Map<String, Object?> j) => Diagnostics(
    hid: Check.fromJson(_map(j['hid'])),
    audio: Check.fromJson(_map(j['audio'])),
    udev: Check.fromJson(_map(j['udev'])),
  );
  Map<String, Object?> toJson() => {'hid': hid.toJson(), 'audio': audio.toJson(), 'udev': udev.toJson()};
}

/// §4.3 `vial_mode.get` の result。
class VialMode {
  const VialMode({required this.active});
  final bool active;
  factory VialMode.fromJson(Map<String, Object?> j) => VialMode(active: j['active'] as bool);
  Map<String, Object?> toJson() => {'active': active};
}

/// §4.4 の `status`。
enum KeyboardState {
  connected('connected'),
  notFound('not_found'),
  permissionDenied('permission_denied'),
  unsupported('unsupported'),
  error('error'),

  /// このクライアントが知らない値（新しいデーモン）。
  unknown('unknown');

  const KeyboardState(this.wire);
  final String wire;

  static KeyboardState parse(String s) => values.firstWhere((v) => v.wire == s && v != unknown, orElse: () => unknown);
}

/// §4.4 Keyboard。
class KeyboardInfo {
  const KeyboardInfo({
    required this.name,
    this.manufacturer,
    this.product,
    required this.vendorId,
    required this.productId,
    required this.path,
    required this.viaProtocol,
    required this.vialProtocol,
    required this.keyboardUid,
  });

  final String name;
  final String? manufacturer;
  final String? product;
  final int vendorId;
  final int productId;
  final String path;
  final int viaProtocol;
  final int vialProtocol;
  final String keyboardUid;

  factory KeyboardInfo.fromJson(Map<String, Object?> j) => KeyboardInfo(
    name: j['name'] as String,
    manufacturer: j['manufacturer'] as String?,
    product: j['product'] as String?,
    vendorId: j['vendor_id'] as int,
    productId: j['product_id'] as int,
    path: j['path'] as String,
    viaProtocol: j['via_protocol'] as int,
    vialProtocol: j['vial_protocol'] as int,
    keyboardUid: j['keyboard_uid'] as String,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    if (manufacturer != null) 'manufacturer': manufacturer,
    if (product != null) 'product': product,
    'vendor_id': vendorId,
    'product_id': productId,
    'path': path,
    'via_protocol': viaProtocol,
    'vial_protocol': vialProtocol,
    'keyboard_uid': keyboardUid,
  };
}

/// §4.4 `keyboard.get` の result（§5.3 の data も同じ）。
class KeyboardStatus {
  const KeyboardStatus({required this.state, required this.wireStatus, this.message, this.keyboard});

  final KeyboardState state;

  /// 受け取ったままの `status`（未知の値の往復用）。
  final String wireStatus;
  final String? message;
  final KeyboardInfo? keyboard;

  bool get isConnected => state == KeyboardState.connected && keyboard != null;

  factory KeyboardStatus.fromJson(Map<String, Object?> j) {
    final s = j['status'] as String;
    final kb = j['keyboard'];
    return KeyboardStatus(
      state: KeyboardState.parse(s),
      wireStatus: s,
      message: j['message'] as String?,
      keyboard: kb is Map ? KeyboardInfo.fromJson(kb.cast()) : null,
    );
  }

  Map<String, Object?> toJson() => {
    'status': wireStatus,
    if (message != null) 'message': message,
    if (keyboard != null) 'keyboard': keyboard!.toJson(),
  };
}

/// §4.5 Key（配列図のキー1個。座標の単位は KLE の 1u）。
class LayoutKey {
  const LayoutKey({
    required this.row,
    required this.col,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.r = 0,
    this.rx = 0,
    this.ry = 0,
    this.layoutIndex,
    this.layoutOption,
  });

  final int row;
  final int col;
  final double x;
  final double y;
  final double w;
  final double h;
  final double r;
  final double rx;
  final double ry;
  final int? layoutIndex;
  final int? layoutOption;

  factory LayoutKey.fromJson(Map<String, Object?> j) => LayoutKey(
    row: j['row'] as int,
    col: j['col'] as int,
    x: (j['x'] as num).toDouble(),
    y: (j['y'] as num).toDouble(),
    w: (j['w'] as num).toDouble(),
    h: (j['h'] as num).toDouble(),
    r: (j['r'] as num? ?? 0).toDouble(),
    rx: (j['rx'] as num? ?? 0).toDouble(),
    ry: (j['ry'] as num? ?? 0).toDouble(),
    layoutIndex: j['layout_index'] as int?,
    layoutOption: j['layout_option'] as int?,
  );

  Map<String, Object?> toJson() => {
    'row': row,
    'col': col,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    'r': r,
    'rx': rx,
    'ry': ry,
    if (layoutIndex != null) 'layout_index': layoutIndex,
    if (layoutOption != null) 'layout_option': layoutOption,
  };
}

/// §4.5 Label。
class LayoutLabel {
  const LayoutLabel({required this.name, required this.options});
  final String name;
  final List<String> options;

  factory LayoutLabel.fromJson(Map<String, Object?> j) =>
      LayoutLabel(name: j['name'] as String, options: (j['options'] as List).cast<String>());
  Map<String, Object?> toJson() => {'name': name, 'options': options};
}

/// §4.5 Layout。
class KeyboardLayout {
  const KeyboardLayout({required this.keys, required this.labels, required this.choices});
  final List<LayoutKey> keys;
  final List<LayoutLabel> labels;
  final List<int> choices;

  factory KeyboardLayout.fromJson(Map<String, Object?> j) => KeyboardLayout(
    keys: [for (final k in j['keys'] as List) LayoutKey.fromJson(_map(k))],
    labels: [for (final l in j['labels'] as List) LayoutLabel.fromJson(_map(l))],
    choices: (j['choices'] as List).cast<int>(),
  );
  Map<String, Object?> toJson() => {
    'keys': [for (final k in keys) k.toJson()],
    'labels': [for (final l in labels) l.toJson()],
    'choices': choices,
  };
}

/// §4.5 `keymap.get` の result。
class KeymapData {
  const KeymapData({
    required this.layers,
    required this.rows,
    required this.cols,
    required this.keycodeVersion,
    required this.layout,
    required this.keymap,
  });

  final int layers;
  final int rows;
  final int cols;

  /// キーコード表のバージョン（5 / 6）。
  final int keycodeVersion;
  final KeyboardLayout layout;

  /// `keymap[layer][row][col]`。
  final List<List<List<int>>> keymap;

  int keycodeAt(int layer, int row, int col) => keymap[layer][row][col];

  /// 1 キーだけ差し替えた写しを作る。
  KeymapData withKey(int layer, int row, int col, int keycode) {
    final copy = [
      for (final l in keymap) [for (final r in l) List<int>.of(r)],
    ];
    copy[layer][row][col] = keycode;
    return KeymapData(
      layers: layers,
      rows: rows,
      cols: cols,
      keycodeVersion: keycodeVersion,
      layout: layout,
      keymap: copy,
    );
  }

  factory KeymapData.fromJson(Map<String, Object?> j) => KeymapData(
    layers: j['layers'] as int,
    rows: j['rows'] as int,
    cols: j['cols'] as int,
    keycodeVersion: j['keycode_version'] as int,
    layout: KeyboardLayout.fromJson(_map(j['layout'])),
    keymap: [
      for (final l in j['keymap'] as List) [for (final r in l as List) (r as List).cast<int>()],
    ],
  );

  Map<String, Object?> toJson() => {
    'layers': layers,
    'rows': rows,
    'cols': cols,
    'keycode_version': keycodeVersion,
    'layout': layout.toJson(),
    'keymap': keymap,
  };
}

/// §4.6 `keymap.set_key` の params。
class SetKeyParams {
  const SetKeyParams({
    required this.layer,
    required this.row,
    required this.col,
    required this.keycode,
    required this.expected,
  });
  final int layer;
  final int row;
  final int col;
  final int keycode;
  final int expected;

  factory SetKeyParams.fromJson(Map<String, Object?> j) => SetKeyParams(
    layer: j['layer'] as int,
    row: j['row'] as int,
    col: j['col'] as int,
    keycode: j['keycode'] as int,
    expected: j['expected'] as int,
  );
  Map<String, Object?> toJson() => {'layer': layer, 'row': row, 'col': col, 'keycode': keycode, 'expected': expected};
}

/// §4.6 `keymap.set_key` の result。
class SetKeyResult {
  const SetKeyResult({
    required this.layer,
    required this.row,
    required this.col,
    required this.before,
    required this.after,
    required this.written,
  });
  final int layer;
  final int row;
  final int col;
  final int before;
  final int after;
  final bool written;

  factory SetKeyResult.fromJson(Map<String, Object?> j) => SetKeyResult(
    layer: j['layer'] as int,
    row: j['row'] as int,
    col: j['col'] as int,
    before: j['before'] as int,
    after: j['after'] as int,
    written: j['written'] as bool,
  );
  Map<String, Object?> toJson() => {
    'layer': layer,
    'row': row,
    'col': col,
    'before': before,
    'after': after,
    'written': written,
  };
}

/// §4.7 Change（`keymap.apply` の1キーぶん）。
class ApplyChange {
  const ApplyChange({
    required this.layer,
    required this.row,
    required this.col,
    required this.keycode,
    required this.expected,
  });
  final int layer;
  final int row;
  final int col;
  final int keycode;
  final int expected;

  factory ApplyChange.fromJson(Map<String, Object?> j) => ApplyChange(
    layer: j['layer'] as int,
    row: j['row'] as int,
    col: j['col'] as int,
    keycode: j['keycode'] as int,
    expected: j['expected'] as int,
  );
  Map<String, Object?> toJson() => {'layer': layer, 'row': row, 'col': col, 'keycode': keycode, 'expected': expected};
}

/// §4.7 `keymap.apply` の params。
class ApplyParams {
  const ApplyParams({required this.changes});
  final List<ApplyChange> changes;

  factory ApplyParams.fromJson(Map<String, Object?> j) =>
      ApplyParams(changes: [for (final c in j['changes'] as List) ApplyChange.fromJson(_map(c))]);
  Map<String, Object?> toJson() => {
    'changes': [for (final c in changes) c.toJson()],
  };
}

/// §4.7 `keymap.apply` の result。各要素の形は §4.6 の result と同じ。
class ApplyResult {
  const ApplyResult({required this.changes});
  final List<SetKeyResult> changes;

  factory ApplyResult.fromJson(Map<String, Object?> j) =>
      ApplyResult(changes: [for (final c in j['changes'] as List) SetKeyResult.fromJson(_map(c))]);
  Map<String, Object?> toJson() => {
    'changes': [for (final c in changes) c.toJson()],
  };
}

/// キーの位置（§4.7 の `failed` など）。
class KeyLocation {
  const KeyLocation({required this.layer, required this.row, required this.col});
  final int layer;
  final int row;
  final int col;

  factory KeyLocation.fromJson(Map<String, Object?> j) =>
      KeyLocation(layer: j['layer'] as int, row: j['row'] as int, col: j['col'] as int);
  Map<String, Object?> toJson() => {'layer': layer, 'row': row, 'col': col};
}

/// §4.7 Conflict（食い違ったキー1個）。
class KeyConflict {
  const KeyConflict({
    required this.layer,
    required this.row,
    required this.col,
    required this.expected,
    required this.actual,
  });
  final int layer;
  final int row;
  final int col;
  final int expected;
  final int actual;

  factory KeyConflict.fromJson(Map<String, Object?> j) => KeyConflict(
    layer: j['layer'] as int,
    row: j['row'] as int,
    col: j['col'] as int,
    expected: j['expected'] as int,
    actual: j['actual'] as int,
  );
  Map<String, Object?> toJson() => {'layer': layer, 'row': row, 'col': col, 'expected': expected, 'actual': actual};
}

/// §4.7 `conflict` のときの `error.data`。
class ApplyConflictData {
  const ApplyConflictData({required this.conflicts});
  final List<KeyConflict> conflicts;

  factory ApplyConflictData.fromJson(Map<String, Object?> j) =>
      ApplyConflictData(conflicts: [for (final c in j['conflicts'] as List) KeyConflict.fromJson(_map(c))]);
  Map<String, Object?> toJson() => {
    'conflicts': [for (final c in conflicts) c.toJson()],
  };
}

/// §4.7 途中で止まったとき（`verify_failed` / `device_error`）の `error.data`。
class ApplyPartialData {
  const ApplyPartialData({required this.applied, required this.failed});
  final List<SetKeyResult> applied;
  final KeyLocation failed;

  factory ApplyPartialData.fromJson(Map<String, Object?> j) => ApplyPartialData(
    applied: [for (final c in j['applied'] as List) SetKeyResult.fromJson(_map(c))],
    failed: KeyLocation.fromJson(_map(j['failed'])),
  );
  Map<String, Object?> toJson() => {
    'applied': [for (final c in applied) c.toJson()],
    'failed': failed.toJson(),
  };
}

/// §5.4 `keymap.changed` の data。
class KeyChanged {
  const KeyChanged({required this.layer, required this.row, required this.col, required this.keycode});
  final int layer;
  final int row;
  final int col;
  final int keycode;

  factory KeyChanged.fromJson(Map<String, Object?> j) =>
      KeyChanged(layer: j['layer'] as int, row: j['row'] as int, col: j['col'] as int, keycode: j['keycode'] as int);
  Map<String, Object?> toJson() => {'layer': layer, 'row': row, 'col': col, 'keycode': keycode};
}

// ---------------------------------------------------------------------------
// イベント
// ---------------------------------------------------------------------------

/// イベント（§5）。
sealed class IpcEvent {
  const IpcEvent();

  String get name;
  Map<String, Object?> get data;

  Map<String, Object?> toJson() => {'event': name, 'data': data};

  factory IpcEvent.fromJson(Map<String, Object?> json) {
    final name = json['event'] as String;
    final data = _map(json['data'] ?? const <String, Object?>{});
    return switch (name) {
      VialModeChanged.eventName => VialModeChanged(VialMode.fromJson(data)),
      DiagnosticsChanged.eventName => DiagnosticsChanged(Diagnostics.fromJson(data)),
      KeyboardChanged.eventName => KeyboardChanged(KeyboardStatus.fromJson(data)),
      KeymapChangedEvent.eventName => KeymapChangedEvent(KeyChanged.fromJson(data)),
      _ => UnknownEvent(name, data),
    };
  }
}

/// §5.1
class VialModeChanged extends IpcEvent {
  const VialModeChanged(this.mode);
  static const eventName = 'vial_mode.changed';
  final VialMode mode;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => mode.toJson();
}

/// §5.2
class DiagnosticsChanged extends IpcEvent {
  const DiagnosticsChanged(this.diagnostics);
  static const eventName = 'diagnostics.changed';
  final Diagnostics diagnostics;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => diagnostics.toJson();
}

/// §5.3
class KeyboardChanged extends IpcEvent {
  const KeyboardChanged(this.status);
  static const eventName = 'keyboard.changed';
  final KeyboardStatus status;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => status.toJson();
}

/// §5.4
class KeymapChangedEvent extends IpcEvent {
  const KeymapChangedEvent(this.change);
  static const eventName = 'keymap.changed';
  final KeyChanged change;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => change.toJson();
}

/// 知らないイベント（新しいデーモン）。無視してよい。
class UnknownEvent extends IpcEvent {
  const UnknownEvent(this.name, this.data);
  @override
  final String name;
  @override
  final Map<String, Object?> data;
}

/// method 名（§4）。
abstract final class IpcMethods {
  static const hello = 'hello';
  static const diagnosticsGet = 'diagnostics.get';
  static const vialModeGet = 'vial_mode.get';
  static const keyboardGet = 'keyboard.get';
  static const keymapGet = 'keymap.get';
  static const keymapSetKey = 'keymap.set_key';
  static const keymapApply = 'keymap.apply';
}
