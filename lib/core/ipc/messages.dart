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
  // 2026-12-19 追加（マクロ・ユーザー定義アクション）
  static const notFound = 'not_found';
  static const invalidDefinition = 'invalid_definition';
  static const planExpired = 'plan_expired';
  static const approvalRequired = 'approval_required';
  static const hashMismatch = 'hash_mismatch';
  static const unsupported = 'unsupported';
  static const permissionDenied = 'permission_denied';
  static const executionFailed = 'execution_failed';
  static const timeout = 'timeout';
  // 2026-12-19 追加（CLI・AI エージェント連携）
  static const approvalRejected = 'approval_rejected';
  static const approvalTimeout = 'approval_timeout';
  static const guardrailBlocked = 'guardrail_blocked';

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
  const HelloParams({
    required this.token,
    required this.protocolVersion,
    required this.client,
    this.kind,
    this.interactive,
    this.agentSession,
  });
  final String token;
  final int protocolVersion;
  final String client;

  /// 呼び出し元の種類 `gui` / `cli`（2026-12-19 追加。GUI は省略してよい）。
  final String? kind;
  final bool? interactive;
  final bool? agentSession;

  factory HelloParams.fromJson(Map<String, Object?> j) => HelloParams(
    token: j['token'] as String,
    protocolVersion: j['protocol_version'] as int,
    client: j['client'] as String,
    kind: j['kind'] as String?,
    interactive: j['interactive'] as bool?,
    agentSession: j['agent_session'] as bool?,
  );
  Map<String, Object?> toJson() => {
    'token': token,
    'protocol_version': protocolVersion,
    'client': client,
    if (kind != null) 'kind': kind,
    if (interactive != null) 'interactive': interactive,
    if (agentSession != null) 'agent_session': agentSession,
  };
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
  const Diagnostics({required this.hid, required this.audio, required this.udev, this.uinput});
  final Check hid;
  final Check audio;
  final Check udev;

  /// マクロのキー送信用 `/dev/uinput`（2026-12-19 追加。古いデーモンは送らない）。
  final Check? uinput;

  factory Diagnostics.fromJson(Map<String, Object?> j) => Diagnostics(
    hid: Check.fromJson(_map(j['hid'])),
    audio: Check.fromJson(_map(j['audio'])),
    udev: Check.fromJson(_map(j['udev'])),
    uinput: j['uinput'] is Map ? Check.fromJson(_map(j['uinput'])) : null,
  );
  Map<String, Object?> toJson() => {
    'hid': hid.toJson(),
    'audio': audio.toJson(),
    'udev': udev.toJson(),
    if (uinput != null) 'uinput': uinput!.toJson(),
  };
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

  /// Vialモードのためデーモンが手放している（未接続のエラーではない）。
  closedByVialMode('closed_by_vial_mode'),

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
    this.revision,
  });

  final int layers;
  final int rows;
  final int cols;

  /// キーコード表のバージョン（5 / 6）。
  final int keycodeVersion;
  final KeyboardLayout layout;

  /// `keymap[layer][row][col]`。
  final List<List<List<int>>> keymap;

  /// キーマップ全体のハッシュ（2026-12-19 追加。古いデーモンは送らない）。
  final String? revision;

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
      revision: revision,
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
    revision: j['revision'] as String?,
  );

  Map<String, Object?> toJson() => {
    'layers': layers,
    'rows': rows,
    'cols': cols,
    'keycode_version': keycodeVersion,
    'layout': layout.toJson(),
    'keymap': keymap,
    if (revision != null) 'revision': revision,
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
  const ApplyParams({
    required this.changes,
    this.historyGoto,
    this.dryRun,
    this.baseRevision,
    this.command,
    this.waitSecs,
    this.trialSecs,
    this.noWait = false,
  });
  final List<ApplyChange> changes;

  /// この下書きが履歴のどの位置を開いたものか（§4.21 の `cursor`。2026-12-19 追加）。
  final int? historyGoto;

  /// CLI 用（§4.7。2026-12-19 追加）。GUI は使わない。
  final bool? dryRun;
  final String? baseRevision;
  final String? command;
  final int? waitSecs;

  /// 試し打ちにする秒数（CLI 用。§4.38）。
  final int? trialSecs;

  /// 承認を待たずに ID だけ返してもらう（CLI 用。§4.41）。
  final bool noWait;

  factory ApplyParams.fromJson(Map<String, Object?> j) => ApplyParams(
    changes: [for (final c in j['changes'] as List) ApplyChange.fromJson(_map(c))],
    historyGoto: j['history_goto'] as int?,
    dryRun: j['dry_run'] as bool?,
    baseRevision: j['base_revision'] as String?,
    command: j['command'] as String?,
    waitSecs: j['wait_secs'] as int?,
    trialSecs: j['trial_secs'] as int?,
    noWait: j['no_wait'] as bool? ?? false,
  );
  Map<String, Object?> toJson() => {
    'changes': [for (final c in changes) c.toJson()],
    if (historyGoto != null) 'history_goto': historyGoto,
    if (dryRun != null) 'dry_run': dryRun,
    if (baseRevision != null) 'base_revision': baseRevision,
    if (command != null) 'command': command,
    if (waitSecs != null) 'wait_secs': waitSecs,
    if (trialSecs != null) 'trial_secs': trialSecs,
    if (noWait) 'no_wait': noWait,
  };
}

/// §4.7 `keymap.apply` の result。各要素の形は §4.6 の result と同じ。
class ApplyResult {
  const ApplyResult({required this.changes, this.dryRun, this.guard, this.approvalId, this.historyId, this.trial});
  final List<SetKeyResult> changes;

  /// `dry_run` で呼んだときだけ true（GUI は使わない）。
  final bool? dryRun;
  final GuardReport? guard;
  final String? approvalId;
  final int? historyId;

  /// 試し打ちを始めたときだけ。
  final TrialStatus? trial;

  factory ApplyResult.fromJson(Map<String, Object?> j) => ApplyResult(
    changes: [for (final c in j['changes'] as List) SetKeyResult.fromJson(_map(c))],
    dryRun: j['dry_run'] as bool?,
    guard: j['guard'] is Map ? GuardReport.fromJson(_map(j['guard'])) : null,
    approvalId: j['approval_id'] as String?,
    historyId: j['history_id'] as int?,
    trial: j['trial'] is Map ? TrialStatus.fromJson(_map(j['trial'])) : null,
  );
  Map<String, Object?> toJson() => {
    'changes': [for (final c in changes) c.toJson()],
    if (dryRun != null) 'dry_run': dryRun,
    if (guard != null) 'guard': guard!.toJson(),
    if (approvalId != null) 'approval_id': approvalId,
    if (historyId != null) 'history_id': historyId,
    if (trial != null) 'trial': trial!.toJson(),
  };
}

/// §4.38 の TrialStatus。`remainingSecs` が 0 なら、期限が切れて復帰を待っている。
class TrialStatus {
  const TrialStatus({
    required this.keyboardUid,
    required this.seconds,
    required this.remainingSecs,
    required this.changedCount,
  });
  final String keyboardUid;
  final int seconds;
  final int remainingSecs;
  final int changedCount;

  factory TrialStatus.fromJson(Map<String, Object?> j) => TrialStatus(
    keyboardUid: j['keyboard_uid'] as String,
    seconds: j['seconds'] as int,
    remainingSecs: j['remaining_secs'] as int,
    changedCount: j['changed_count'] as int,
  );
  Map<String, Object?> toJson() => {
    'keyboard_uid': keyboardUid,
    'seconds': seconds,
    'remaining_secs': remainingSecs,
    'changed_count': changedCount,
  };
}

/// §4.38 `trial.get` の result。
class TrialGetResult {
  const TrialGetResult([this.trial]);
  final TrialStatus? trial;

  factory TrialGetResult.fromJson(Map<String, Object?> j) =>
      TrialGetResult(j['trial'] is Map ? TrialStatus.fromJson(_map(j['trial'])) : null);
  Map<String, Object?> toJson() => {if (trial != null) 'trial': trial!.toJson()};
}

/// §4.39・§4.40 の result と `trial.kept` / `trial.reverted` の data。
class TrialEnded {
  const TrialEnded({required this.keyboardUid, required this.changedCount, this.skippedCount = 0});
  final String keyboardUid;
  final int changedCount;

  /// 外で変えられていたので戻さなかったキーの数。
  final int skippedCount;

  factory TrialEnded.fromJson(Map<String, Object?> j) => TrialEnded(
    keyboardUid: j['keyboard_uid'] as String,
    changedCount: j['changed_count'] as int,
    skippedCount: j['skipped_count'] as int? ?? 0,
  );
  Map<String, Object?> toJson() => {
    'keyboard_uid': keyboardUid,
    'changed_count': changedCount,
    'skipped_count': skippedCount,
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
// マクロ・ユーザー定義アクション（§4.8〜§4.16）
// ---------------------------------------------------------------------------

/// MacroStatus / ActionStatus（ipc.md「状態」）。未知の値もそのまま文字列で持つ。
abstract final class ApprovalStatus {
  static const approved = 'approved';
  static const unapproved = 'unapproved';
  static const modified = 'modified';
  static const invalid = 'invalid';

  /// §5.7 `action.changed` だけ。
  static const removed = 'removed';
}

/// Action（ipc.md「Action」）。`type` 以外のフィールドは [fields] にそのまま持つ（知らない type も壊さない）。
class MacroAction {
  const MacroAction(this.type, [this.fields = const {}]);

  final String type;

  /// `type` 以外のキー（`keys` / `text` / `command` / `timeout_ms` など）。
  final Map<String, Object?> fields;

  static const sendKeys = 'send_keys';
  static const pasteText = 'paste_text';
  static const openApp = 'open_app';
  static const runCommand = 'run_command';
  static const transformPaste = 'transform_paste';
  static const delay = 'delay';
  static const notify = 'notify';
  static const custom = 'custom';
  static const openUrl = 'open_url';
  static const media = 'media';
  static const callMacro = 'call_macro';

  /// 組み込みの type（GUI の「アクションを追加」の並び）。
  static const types = [
    sendKeys,
    pasteText,
    openApp,
    openUrl,
    media,
    runCommand,
    transformPaste,
    delay,
    notify,
    callMacro,
    custom,
  ];

  Object? operator [](String key) => fields[key];

  String? str(String key) => fields[key] as String?;
  int? integer(String key) => (fields[key] as num?)?.toInt();

  /// 1 つのフィールドを差し替えた写し。`value` が null ならキーを消す。
  MacroAction withField(String key, Object? value) {
    final next = Map<String, Object?>.of(fields);
    if (value == null) {
      next.remove(key);
    } else {
      next[key] = value;
    }
    return MacroAction(type, Map.unmodifiable(next));
  }

  factory MacroAction.fromJson(Map<String, Object?> j) =>
      MacroAction(j['type'] as String, Map.unmodifiable({...j}..remove('type')));

  Map<String, Object?> toJson() => {'type': type, ...fields};
}

/// `media` の `command`（ipc.md「Action」）。
abstract final class MediaCommand {
  static const playPause = 'play_pause';
  static const next = 'next';
  static const previous = 'previous';
  static const volumeUp = 'volume_up';
  static const volumeDown = 'volume_down';
  static const mute = 'mute';

  static const all = [playPause, next, previous, volumeUp, volumeDown, mute];
}

/// §4.10 CalledMacro（`call_macro` の呼び先）。
class CalledMacro {
  const CalledMacro({required this.id, required this.name, required this.status, this.content});
  final String id;
  final String name;
  final String status;

  /// `.atmacro` の全文。
  final String? content;

  factory CalledMacro.fromJson(Map<String, Object?> j) => CalledMacro(
    id: j['id'] as String,
    name: j['name'] as String,
    status: j['status'] as String,
    content: j['content'] as String?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'status': status,
    if (content != null) 'content': content,
  };
}

/// Macro（`{id, name, actions}`）。
class MacroDef {
  const MacroDef({required this.id, required this.name, required this.actions});
  final String id;
  final String name;
  final List<MacroAction> actions;

  factory MacroDef.fromJson(Map<String, Object?> j) => MacroDef(
    id: j['id'] as String,
    name: j['name'] as String,
    actions: [for (final a in j['actions'] as List) MacroAction.fromJson(_map(a))],
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'actions': [for (final a in actions) a.toJson()],
  };
}

/// §4.8 MacroSummary。
class MacroSummary {
  const MacroSummary({
    required this.id,
    required this.name,
    required this.revision,
    required this.status,
    required this.actionCount,
    this.message,
  });
  final String id;
  final String name;
  final String revision;
  final String status;
  final int actionCount;
  final String? message;

  factory MacroSummary.fromJson(Map<String, Object?> j) => MacroSummary(
    id: j['id'] as String,
    name: j['name'] as String,
    revision: j['revision'] as String,
    status: j['status'] as String,
    actionCount: j['action_count'] as int,
    message: j['message'] as String?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'revision': revision,
    'status': status,
    'action_count': actionCount,
    if (message != null) 'message': message,
  };
}

/// §4.8 `macro.list` の result。
class MacroListResult {
  const MacroListResult(this.macros);
  final List<MacroSummary> macros;
  factory MacroListResult.fromJson(Map<String, Object?> j) =>
      MacroListResult([for (final m in j['macros'] as List) MacroSummary.fromJson(_map(m))]);
  Map<String, Object?> toJson() => {
    'macros': [for (final m in macros) m.toJson()],
  };
}

/// §4.9 `macro.get` の result。
class MacroGetResult {
  const MacroGetResult({required this.macro, required this.revision, required this.status});
  final MacroDef macro;
  final String revision;
  final String status;
  factory MacroGetResult.fromJson(Map<String, Object?> j) => MacroGetResult(
    macro: MacroDef.fromJson(_map(j['macro'])),
    revision: j['revision'] as String,
    status: j['status'] as String,
  );
  Map<String, Object?> toJson() => {'macro': macro.toJson(), 'revision': revision, 'status': status};
}

/// §4.10 の `op`。
abstract final class MacroOp {
  static const create = 'create';
  static const update = 'update';
  static const delete = 'delete';
}

/// §4.10 `macro.plan` の params。
class MacroPlanParams {
  const MacroPlanParams._(this.op, {this.macro, this.id, this.baseRevision});
  const MacroPlanParams.create(MacroDef macro) : this._(MacroOp.create, macro: macro);
  const MacroPlanParams.update(MacroDef macro, String baseRevision)
    : this._(MacroOp.update, macro: macro, baseRevision: baseRevision);
  const MacroPlanParams.delete(String id, String baseRevision)
    : this._(MacroOp.delete, id: id, baseRevision: baseRevision);

  final String op;
  final MacroDef? macro;
  final String? id;
  final String? baseRevision;

  factory MacroPlanParams.fromJson(Map<String, Object?> j) => MacroPlanParams._(
    j['op'] as String,
    macro: j['macro'] is Map ? MacroDef.fromJson(_map(j['macro'])) : null,
    id: j['id'] as String?,
    baseRevision: j['base_revision'] as String?,
  );
  Map<String, Object?> toJson() => {
    'op': op,
    if (macro != null) 'macro': macro!.toJson(),
    if (id != null) 'id': id,
    if (baseRevision != null) 'base_revision': baseRevision,
  };
}

/// §4.10 `macro.plan` の result。
class MacroPlanResult {
  const MacroPlanResult({
    required this.planId,
    required this.op,
    required this.id,
    this.baseRevision,
    required this.expiresInMs,
    this.before,
    this.after,
    required this.actions,
    this.macros = const [],
    this.usedBy = const [],
  });
  final String planId;
  final String op;
  final String id;
  final String? baseRevision;
  final int expiresInMs;

  /// 今のファイルの全文（create は無し）。
  final String? before;

  /// 書く全文（delete は無し）。承認ダイアログを出すときは［詳細を見る］で、これをそのまま見せる。
  final String? after;

  /// `after` が呼ぶユーザー定義アクションの全文。
  final List<ActionDetail> actions;

  /// `after` が `call_macro` で呼ぶマクロ（間接も含む）。
  final List<CalledMacro> macros;

  /// `delete` のとき、このマクロを呼んでいるマクロ ID。
  final List<String> usedBy;

  factory MacroPlanResult.fromJson(Map<String, Object?> j) => MacroPlanResult(
    planId: j['plan_id'] as String,
    op: j['op'] as String,
    id: j['id'] as String,
    baseRevision: j['base_revision'] as String?,
    expiresInMs: j['expires_in_ms'] as int,
    before: j['before'] as String?,
    after: j['after'] as String?,
    actions: [for (final a in j['actions'] as List) ActionDetail.fromJson(_map(a))],
    macros: [for (final m in j['macros'] as List? ?? const []) CalledMacro.fromJson(_map(m))],
    usedBy: (j['used_by'] as List? ?? const []).cast<String>(),
  );
  Map<String, Object?> toJson() => {
    'plan_id': planId,
    'op': op,
    'id': id,
    if (baseRevision != null) 'base_revision': baseRevision,
    'expires_in_ms': expiresInMs,
    if (before != null) 'before': before,
    if (after != null) 'after': after,
    'actions': [for (final a in actions) a.toJson()],
    if (macros.isNotEmpty) 'macros': [for (final m in macros) m.toJson()],
    if (usedBy.isNotEmpty) 'used_by': usedBy,
  };
}

/// §4.11 `macro.apply` の result。
class MacroApplyResult {
  const MacroApplyResult({required this.op, required this.id, this.revision});
  final String op;
  final String id;
  final String? revision;
  factory MacroApplyResult.fromJson(Map<String, Object?> j) =>
      MacroApplyResult(op: j['op'] as String, id: j['id'] as String, revision: j['revision'] as String?);
  Map<String, Object?> toJson() => {'op': op, 'id': id, if (revision != null) 'revision': revision};
}

/// §4.12 `macro.test` の result。
class MacroTestResult {
  const MacroTestResult({required this.id, required this.durationMs});
  final String id;
  final int durationMs;
  factory MacroTestResult.fromJson(Map<String, Object?> j) =>
      MacroTestResult(id: j['id'] as String, durationMs: j['duration_ms'] as int);
  Map<String, Object?> toJson() => {'id': id, 'duration_ms': durationMs};
}

/// Param の `type`。
abstract final class ParamType {
  static const string = 'string';
  static const number = 'number';
  static const boolean = 'boolean';
  static const choice = 'choice';
}

/// Param（ユーザー定義アクションの引数の定義1個）。
class ParamDef {
  const ParamDef({
    required this.name,
    required this.type,
    this.required = false,
    this.description,
    this.defaultValue,
    this.choices,
  });
  final String name;
  final String type;
  final bool required;
  final String? description;
  final Object? defaultValue;
  final List<String>? choices;

  factory ParamDef.fromJson(Map<String, Object?> j) => ParamDef(
    name: j['name'] as String,
    type: j['type'] as String,
    required: j['required'] as bool? ?? false,
    description: j['description'] as String?,
    defaultValue: j['default'],
    choices: (j['choices'] as List?)?.cast<String>(),
  );
  Map<String, Object?> toJson() => {
    'name': name,
    'type': type,
    'required': required,
    if (description != null) 'description': description,
    if (defaultValue != null) 'default': defaultValue,
    if (choices != null) 'choices': choices,
  };
}

/// §4.13 ActionSummary。
class ActionSummary {
  const ActionSummary({
    required this.id,
    required this.name,
    this.description,
    required this.status,
    this.hash,
    this.message,
  });
  final String id;
  final String name;
  final String? description;
  final String status;
  final String? hash;
  final String? message;

  factory ActionSummary.fromJson(Map<String, Object?> j) => ActionSummary(
    id: j['id'] as String,
    name: j['name'] as String,
    description: j['description'] as String?,
    status: j['status'] as String,
    hash: j['hash'] as String?,
    message: j['message'] as String?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (description != null) 'description': description,
    'status': status,
    if (hash != null) 'hash': hash,
    if (message != null) 'message': message,
  };
}

/// §4.13 `action.list` の result。
class ActionListResult {
  const ActionListResult(this.actions);
  final List<ActionSummary> actions;
  factory ActionListResult.fromJson(Map<String, Object?> j) =>
      ActionListResult([for (final a in j['actions'] as List) ActionSummary.fromJson(_map(a))]);
  Map<String, Object?> toJson() => {
    'actions': [for (final a in actions) a.toJson()],
  };
}

/// §4.14 FileEntry。
class FileEntry {
  const FileEntry({required this.path, required this.size, this.content});
  final String path;
  final int size;

  /// UTF-8 で 256 KiB 以下なら全文。
  final String? content;
  factory FileEntry.fromJson(Map<String, Object?> j) =>
      FileEntry(path: j['path'] as String, size: j['size'] as int, content: j['content'] as String?);
  Map<String, Object?> toJson() => {'path': path, 'size': size, if (content != null) 'content': content};
}

/// §4.14 FileChange。`change` は `added` / `removed` / `modified`。
class FileChange {
  const FileChange({required this.path, required this.change});
  final String path;
  final String change;
  factory FileChange.fromJson(Map<String, Object?> j) =>
      FileChange(path: j['path'] as String, change: j['change'] as String);
  Map<String, Object?> toJson() => {'path': path, 'change': change};
}

/// §4.14 ActionDetail。
class ActionDetail {
  const ActionDetail({
    required this.id,
    required this.name,
    this.description,
    required this.status,
    this.hash,
    this.message,
    required this.params,
    this.runLinux,
    this.runWindows,
    this.timeoutMs,
    required this.files,
    required this.changedFiles,
    this.dir,
  });
  final String id;
  final String name;
  final String? description;
  final String status;
  final String? hash;
  final String? message;
  final List<ParamDef> params;
  final String? runLinux;
  final String? runWindows;
  final int? timeoutMs;
  final List<FileEntry> files;
  final List<FileChange> changedFiles;

  /// アクションのディレクトリの絶対パス（［フォルダを開く］用。デーモンが返す）。
  final String? dir;

  factory ActionDetail.fromJson(Map<String, Object?> j) {
    final run = _map(j['run'] ?? const <String, Object?>{});
    return ActionDetail(
      id: j['id'] as String,
      name: j['name'] as String,
      description: j['description'] as String?,
      status: j['status'] as String,
      hash: j['hash'] as String?,
      message: j['message'] as String?,
      params: [for (final p in j['params'] as List) ParamDef.fromJson(_map(p))],
      runLinux: run['linux'] as String?,
      runWindows: run['windows'] as String?,
      timeoutMs: j['timeout_ms'] as int?,
      files: [for (final f in j['files'] as List) FileEntry.fromJson(_map(f))],
      changedFiles: [for (final c in j['changed_files'] as List) FileChange.fromJson(_map(c))],
      dir: j['dir'] as String?,
    );
  }
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (description != null) 'description': description,
    'status': status,
    if (hash != null) 'hash': hash,
    if (message != null) 'message': message,
    'params': [for (final p in params) p.toJson()],
    'run': {if (runLinux != null) 'linux': runLinux, if (runWindows != null) 'windows': runWindows},
    if (timeoutMs != null) 'timeout_ms': timeoutMs,
    'files': [for (final f in files) f.toJson()],
    'changed_files': [for (final c in changedFiles) c.toJson()],
    if (dir != null) 'dir': dir,
  };
}

/// §4.14 `action.get` の result。
class ActionGetResult {
  const ActionGetResult(this.action);
  final ActionDetail action;
  factory ActionGetResult.fromJson(Map<String, Object?> j) => ActionGetResult(ActionDetail.fromJson(_map(j['action'])));
  Map<String, Object?> toJson() => {'action': action.toJson()};
}

/// §4.15 の `op`。
abstract final class ActionOp {
  static const approve = 'approve';
  static const remove = 'remove';
}

/// §4.15 `action.plan` の params。
class ActionPlanParams {
  const ActionPlanParams({required this.op, required this.id});
  final String op;
  final String id;
  factory ActionPlanParams.fromJson(Map<String, Object?> j) =>
      ActionPlanParams(op: j['op'] as String, id: j['id'] as String);
  Map<String, Object?> toJson() => {'op': op, 'id': id};
}

/// §4.15 `action.plan` の result。
class ActionPlanResult {
  const ActionPlanResult({
    required this.planId,
    required this.op,
    required this.id,
    required this.hash,
    required this.expiresInMs,
    required this.action,
    required this.usedBy,
  });
  final String planId;
  final String op;
  final String id;
  final String hash;
  final int expiresInMs;
  final ActionDetail action;
  final List<String> usedBy;

  factory ActionPlanResult.fromJson(Map<String, Object?> j) => ActionPlanResult(
    planId: j['plan_id'] as String,
    op: j['op'] as String,
    id: j['id'] as String,
    hash: j['hash'] as String,
    expiresInMs: j['expires_in_ms'] as int,
    action: ActionDetail.fromJson(_map(j['action'])),
    usedBy: (j['used_by'] as List).cast<String>(),
  );
  Map<String, Object?> toJson() => {
    'plan_id': planId,
    'op': op,
    'id': id,
    'hash': hash,
    'expires_in_ms': expiresInMs,
    'action': action.toJson(),
    'used_by': usedBy,
  };
}

/// §4.16 `action.apply` の result。
class ActionApplyResult {
  const ActionApplyResult({required this.op, required this.id, required this.status});
  final String op;
  final String id;
  final String status;
  factory ActionApplyResult.fromJson(Map<String, Object?> j) =>
      ActionApplyResult(op: j['op'] as String, id: j['id'] as String, status: j['status'] as String);
  Map<String, Object?> toJson() => {'op': op, 'id': id, 'status': status};
}

/// §4.31 `action.create` の params。
class ActionCreateParams {
  const ActionCreateParams({required this.id, required this.name, this.description});
  final String id;
  final String name;
  final String? description;
  factory ActionCreateParams.fromJson(Map<String, Object?> j) => ActionCreateParams(
    id: j['id'] as String,
    name: j['name'] as String,
    description: j['description'] as String?,
  );
  Map<String, Object?> toJson() => {'id': id, 'name': name, if (description != null) 'description': description};
}

/// §4.31 `action.create` の result。
class ActionCreateResult {
  const ActionCreateResult({required this.id, required this.status, required this.dir});
  final String id;
  final String status;

  /// 作ったディレクトリの絶対パス。
  final String dir;
  factory ActionCreateResult.fromJson(Map<String, Object?> j) =>
      ActionCreateResult(id: j['id'] as String, status: j['status'] as String, dir: j['dir'] as String);
  Map<String, Object?> toJson() => {'id': id, 'status': status, 'dir': dir};
}

/// §4.28 `bundle.export` / §4.30 `bundle.import` の `kind`。
abstract final class BundleKind {
  static const macro = 'macro';
  static const action = 'action';
}

/// §4.28 `bundle.export` の params。
class BundleExportParams {
  const BundleExportParams({required this.kind, required this.id});
  final String kind;
  final String id;
  factory BundleExportParams.fromJson(Map<String, Object?> j) =>
      BundleExportParams(kind: j['kind'] as String, id: j['id'] as String);
  Map<String, Object?> toJson() => {'kind': kind, 'id': id};
}

/// §4.28 `bundle.export` の result。`pack` は `.atpack` の中身そのまま（GUI が JSON にしてファイルへ書く）。
class BundleExportResult {
  const BundleExportResult({required this.pack});
  final Map<String, Object?> pack;
  factory BundleExportResult.fromJson(Map<String, Object?> j) => BundleExportResult(pack: _map(j['pack']));
  Map<String, Object?> toJson() => {'pack': pack};
}

/// §4.29 `bundle.inspect` の params。
class BundleInspectParams {
  const BundleInspectParams({required this.pack});
  final Map<String, Object?> pack;
  factory BundleInspectParams.fromJson(Map<String, Object?> j) => BundleInspectParams(pack: _map(j['pack']));
  Map<String, Object?> toJson() => {'pack': pack};
}

/// §4.29 `.atpack` の中のマクロ。
class PackMacroInfo {
  const PackMacroInfo({
    required this.id,
    required this.name,
    required this.actionCount,
    required this.uses,
    this.calls = const [],
    required this.exists,
  });
  final String id;
  final String name;
  final int actionCount;

  /// `custom` で呼ぶユーザー定義アクションの ID。
  final List<String> uses;

  /// `call_macro` で直接呼ぶマクロの ID。
  final List<String> calls;

  /// 同じ ID のマクロが既にある。
  final bool exists;
  factory PackMacroInfo.fromJson(Map<String, Object?> j) => PackMacroInfo(
    id: j['id'] as String,
    name: j['name'] as String,
    actionCount: j['action_count'] as int,
    uses: (j['uses'] as List).cast<String>(),
    calls: (j['calls'] as List? ?? const []).cast<String>(),
    exists: j['exists'] as bool,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'action_count': actionCount,
    'uses': uses,
    if (calls.isNotEmpty) 'calls': calls,
    'exists': exists,
  };
}

/// §4.29 `.atpack` の中のアクションのファイル1個。
class PackFileInfo {
  const PackFileInfo({required this.path, required this.size});
  final String path;
  final int size;
  factory PackFileInfo.fromJson(Map<String, Object?> j) =>
      PackFileInfo(path: j['path'] as String, size: j['size'] as int);
  Map<String, Object?> toJson() => {'path': path, 'size': size};
}

/// §4.29 `.atpack` の中のユーザー定義アクション。
class PackActionInfo {
  const PackActionInfo({
    required this.id,
    required this.name,
    this.description,
    required this.files,
    required this.exists,
  });
  final String id;
  final String name;
  final String? description;
  final List<PackFileInfo> files;

  /// 同じ ID のアクションが既にある。
  final bool exists;
  factory PackActionInfo.fromJson(Map<String, Object?> j) => PackActionInfo(
    id: j['id'] as String,
    name: j['name'] as String,
    description: j['description'] as String?,
    files: [for (final f in (j['files'] as List)) PackFileInfo.fromJson(_map(f))],
    exists: j['exists'] as bool,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (description != null) 'description': description,
    'files': [for (final f in files) f.toJson()],
    'exists': exists,
  };
}

/// §4.29 `bundle.inspect` の result。
class BundleInspectResult {
  const BundleInspectResult({required this.macros, required this.actions});
  final List<PackMacroInfo> macros;
  final List<PackActionInfo> actions;
  factory BundleInspectResult.fromJson(Map<String, Object?> j) => BundleInspectResult(
    macros: [for (final m in (j['macros'] as List)) PackMacroInfo.fromJson(_map(m))],
    actions: [for (final a in (j['actions'] as List)) PackActionInfo.fromJson(_map(a))],
  );
  Map<String, Object?> toJson() => {
    'macros': [for (final m in macros) m.toJson()],
    'actions': [for (final a in actions) a.toJson()],
  };
}

/// §4.30 ID が重なるときの扱い。
abstract final class ConflictResolution {
  static const skip = 'skip';
  static const rename = 'rename';
  static const overwrite = 'overwrite';
}

/// §4.30 項目ごとの選択。
class ImportResolution {
  const ImportResolution({required this.kind, required this.id, required this.resolution});
  final String kind;
  final String id;
  final String resolution;
  factory ImportResolution.fromJson(Map<String, Object?> j) =>
      ImportResolution(kind: j['kind'] as String, id: j['id'] as String, resolution: j['resolution'] as String);
  Map<String, Object?> toJson() => {'kind': kind, 'id': id, 'resolution': resolution};
}

/// §4.30 `bundle.import` の params。
class BundleImportParams {
  const BundleImportParams({required this.pack, this.resolutions = const []});
  final Map<String, Object?> pack;
  final List<ImportResolution> resolutions;
  factory BundleImportParams.fromJson(Map<String, Object?> j) => BundleImportParams(
    pack: _map(j['pack']),
    resolutions: [for (final r in ((j['resolutions'] as List?) ?? const [])) ImportResolution.fromJson(_map(r))],
  );
  Map<String, Object?> toJson() => {'pack': pack, 'resolutions': [for (final r in resolutions) r.toJson()]};
}

/// §4.30 取り込み結果の `outcome`。
abstract final class ImportOutcome {
  static const added = 'added';
  static const renamed = 'renamed';
  static const overwritten = 'overwritten';
  static const skipped = 'skipped';
}

/// §4.30 取り込み結果の1行。
class ImportedItem {
  const ImportedItem({required this.id, required this.outcome, this.newId});
  final String id;
  final String outcome;

  /// `renamed` のとき、実際に付けた ID。
  final String? newId;
  factory ImportedItem.fromJson(Map<String, Object?> j) =>
      ImportedItem(id: j['id'] as String, outcome: j['outcome'] as String, newId: j['new_id'] as String?);
  Map<String, Object?> toJson() => {'id': id, 'outcome': outcome, if (newId != null) 'new_id': newId};
}

/// §4.30 `bundle.import` の result。
class BundleImportResult {
  const BundleImportResult({required this.macros, required this.actions});
  final List<ImportedItem> macros;
  final List<ImportedItem> actions;
  factory BundleImportResult.fromJson(Map<String, Object?> j) => BundleImportResult(
    macros: [for (final m in (j['macros'] as List)) ImportedItem.fromJson(_map(m))],
    actions: [for (final a in (j['actions'] as List)) ImportedItem.fromJson(_map(a))],
  );
  Map<String, Object?> toJson() => {
    'macros': [for (final m in macros) m.toJson()],
    'actions': [for (final a in actions) a.toJson()],
  };
}

/// §5.5 `macro.changed` の data。`change` は `created` / `updated` / `deleted`。
class MacroChanged {
  const MacroChanged({required this.id, required this.change, this.revision});
  final String id;
  final String change;
  final String? revision;
  factory MacroChanged.fromJson(Map<String, Object?> j) =>
      MacroChanged(id: j['id'] as String, change: j['change'] as String, revision: j['revision'] as String?);
  Map<String, Object?> toJson() => {'id': id, 'change': change, if (revision != null) 'revision': revision};
}

/// §5.6 `macro.executed` の data（ID と成否・失敗理由だけ）。
class MacroExecuted {
  const MacroExecuted({required this.id, required this.ok, this.errorCode, this.message});
  final String id;
  final bool ok;
  final String? errorCode;
  final String? message;
  factory MacroExecuted.fromJson(Map<String, Object?> j) => MacroExecuted(
    id: j['id'] as String,
    ok: j['ok'] as bool,
    errorCode: j['error_code'] as String?,
    message: j['message'] as String?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'ok': ok,
    if (errorCode != null) 'error_code': errorCode,
    if (message != null) 'message': message,
  };
}

/// §5.7 `action.changed` の data。
class ActionChanged {
  const ActionChanged({required this.id, required this.status, this.message});
  final String id;
  final String status;
  final String? message;
  factory ActionChanged.fromJson(Map<String, Object?> j) =>
      ActionChanged(id: j['id'] as String, status: j['status'] as String, message: j['message'] as String?);
  Map<String, Object?> toJson() => {'id': id, 'status': status, if (message != null) 'message': message};
}

// ---------------------------------------------------------------------------
// キーマップの適用済みの履歴（§4.17〜§4.21・§5.8。2026-12-19 追加）
// ---------------------------------------------------------------------------

/// 出どころ（HistoryEntry の `source`）。未知の値もそのまま持つ。
abstract final class HistorySource {
  static const gui = 'gui';
  static const cli = 'cli';
  static const agent = 'agent';
  static const external = 'external';
  static const trial = 'trial';
}

/// KeymapState（キーマップ全体。`keymap[layer][row][col]`）。
class KeymapState {
  const KeymapState({required this.layers, required this.rows, required this.cols, required this.keymap});
  final int layers;
  final int rows;
  final int cols;
  final List<List<List<int>>> keymap;

  int keycodeAt(int layer, int row, int col) => keymap[layer][row][col];

  factory KeymapState.fromJson(Map<String, Object?> j) => KeymapState(
    layers: j['layers'] as int,
    rows: j['rows'] as int,
    cols: j['cols'] as int,
    keymap: [
      for (final l in j['keymap'] as List) [for (final r in l as List) (r as List).cast<int>()],
    ],
  );
  Map<String, Object?> toJson() => {'layers': layers, 'rows': rows, 'cols': cols, 'keymap': keymap};
}

/// KeyDiff（変わったキー1個）。
class KeyDiff {
  const KeyDiff({required this.layer, required this.row, required this.col, required this.before, required this.after});
  final int layer;
  final int row;
  final int col;
  final int before;
  final int after;

  factory KeyDiff.fromJson(Map<String, Object?> j) => KeyDiff(
    layer: j['layer'] as int,
    row: j['row'] as int,
    col: j['col'] as int,
    before: j['before'] as int,
    after: j['after'] as int,
  );
  Map<String, Object?> toJson() => {'layer': layer, 'row': row, 'col': col, 'before': before, 'after': after};
}

/// HistoryEntry（履歴1件の全体。§4.18）。`before` / `after` の形は `target` で決まるので、生の JSON で持つ。
class HistoryEntry {
  const HistoryEntry({
    required this.id,
    required this.at,
    required this.source,
    required this.target,
    required this.summary,
    required this.before,
    required this.after,
    this.approval,
  });
  final int id;
  final String at;
  final String source;
  final String target;
  final String summary;
  final Map<String, Object?> before;
  final Map<String, Object?> after;
  final String? approval;

  /// `target` が `keymap` のときの状態。
  KeymapState? get keymapBefore => target == 'keymap' ? KeymapState.fromJson(before) : null;
  KeymapState? get keymapAfter => target == 'keymap' ? KeymapState.fromJson(after) : null;

  factory HistoryEntry.fromJson(Map<String, Object?> j) => HistoryEntry(
    id: j['id'] as int,
    at: j['at'] as String,
    source: j['source'] as String,
    target: j['target'] as String,
    summary: j['summary'] as String,
    before: _map(j['before']),
    after: _map(j['after']),
    approval: j['approval'] as String?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'at': at,
    'source': source,
    'target': target,
    'summary': summary,
    'before': before,
    'after': after,
    if (approval != null) 'approval': approval,
  };
}

/// HistorySummary（一覧の1件。変わったキーは先頭 8 件まで）。
class HistorySummary {
  const HistorySummary({
    required this.id,
    required this.at,
    required this.source,
    required this.target,
    required this.summary,
    required this.changedCount,
    required this.changes,
    this.approval,
  });
  final int id;
  final String at;
  final String source;
  final String target;
  final String summary;
  final int changedCount;
  final List<KeyDiff> changes;
  final String? approval;

  factory HistorySummary.fromJson(Map<String, Object?> j) => HistorySummary(
    id: j['id'] as int,
    at: j['at'] as String,
    source: j['source'] as String,
    target: j['target'] as String,
    summary: j['summary'] as String,
    changedCount: j['changed_count'] as int,
    changes: [for (final c in j['changes'] as List) KeyDiff.fromJson(_map(c))],
    approval: j['approval'] as String?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'at': at,
    'source': source,
    'target': target,
    'summary': summary,
    if (approval != null) 'approval': approval,
    'changed_count': changedCount,
    'changes': [for (final c in changes) c.toJson()],
  };
}

/// §4.17 `history.list` の result（`entries` は古い順）。
class HistoryListResult {
  const HistoryListResult({required this.keyboardUid, required this.cursor, required this.entries});
  final String keyboardUid;
  final int cursor;
  final List<HistorySummary> entries;

  factory HistoryListResult.fromJson(Map<String, Object?> j) => HistoryListResult(
    keyboardUid: j['keyboard_uid'] as String,
    cursor: j['cursor'] as int,
    entries: [for (final e in j['entries'] as List) HistorySummary.fromJson(_map(e))],
  );
  Map<String, Object?> toJson() => {
    'keyboard_uid': keyboardUid,
    'cursor': cursor,
    'entries': [for (final e in entries) e.toJson()],
  };
}

/// §4.18 `history.get` の result。
class HistoryGetResult {
  const HistoryGetResult(this.entry);
  final HistoryEntry entry;
  factory HistoryGetResult.fromJson(Map<String, Object?> j) =>
      HistoryGetResult(HistoryEntry.fromJson(_map(j['entry'])));
  Map<String, Object?> toJson() => {'entry': entry.toJson()};
}

/// §4.19〜§4.21 `history.undo` / `history.redo` / `history.goto` の result。
class HistoryMoveResult {
  const HistoryMoveResult({required this.cursor, required this.keymap, this.entry, this.external});
  final int cursor;
  final KeymapState keymap;
  final HistorySummary? entry;

  /// 照合で外部変更を記録したときだけ。
  final HistorySummary? external;

  factory HistoryMoveResult.fromJson(Map<String, Object?> j) => HistoryMoveResult(
    cursor: j['cursor'] as int,
    keymap: KeymapState.fromJson(_map(j['keymap'])),
    entry: j['entry'] is Map ? HistorySummary.fromJson(_map(j['entry'])) : null,
    external: j['external'] is Map ? HistorySummary.fromJson(_map(j['external'])) : null,
  );
  Map<String, Object?> toJson() => {
    'cursor': cursor,
    'keymap': keymap.toJson(),
    if (entry != null) 'entry': entry!.toJson(),
    if (external != null) 'external': external!.toJson(),
  };
}

/// §5.8 `history.changed` の data。
class HistoryChanged {
  const HistoryChanged({required this.keyboardUid, required this.cursor, this.source, this.entryId, this.changedCount});
  final String keyboardUid;
  final int cursor;

  /// 今回**書いた**項目の出どころ（`gui` / `cli` / `agent`。2026-12-19 追加）。`agent` だけが AI の変更（`cli` は人間が端末から実行したもの）。
  final String? source;
  final int? entryId;
  final int? changedCount;

  /// AI（エージェント。非対話の実行）が書いた変更か。人間の CLI 操作（`cli`）は含めない。
  bool get isAgentWrite => source == HistorySource.agent;

  /// 人間が端末から CLI で書いた変更か。
  bool get isCliWrite => source == HistorySource.cli;

  factory HistoryChanged.fromJson(Map<String, Object?> j) => HistoryChanged(
    keyboardUid: j['keyboard_uid'] as String,
    cursor: j['cursor'] as int,
    source: j['source'] as String?,
    entryId: j['entry_id'] as int?,
    changedCount: j['changed_count'] as int?,
  );
  Map<String, Object?> toJson() => {
    'keyboard_uid': keyboardUid,
    'cursor': cursor,
    if (source != null) 'source': source,
    if (entryId != null) 'entry_id': entryId,
    if (changedCount != null) 'changed_count': changedCount,
  };
}

// ---------------------------------------------------------------------------
// CLI・AI エージェント連携（§4.22〜§4.27・§5.9〜§5.10。2026-12-19 追加）
// ---------------------------------------------------------------------------

/// ガードレールの検査結果1件（§4.22）。
class Finding {
  const Finding({required this.guard, required this.code, required this.message, required this.blocking});
  final String guard;
  final String code;
  final String message;
  final bool blocking;

  factory Finding.fromJson(Map<String, Object?> j) => Finding(
    guard: j['guard'] as String,
    code: j['code'] as String,
    message: j['message'] as String,
    blocking: j['blocking'] as bool,
  );
  Map<String, Object?> toJson() => {'guard': guard, 'code': code, 'message': message, 'blocking': blocking};
}

/// §4.22 `GuardReport`。
class GuardReport {
  const GuardReport({
    required this.findings,
    required this.blocked,
    required this.approvalRequired,
    required this.changedCount,
    required this.maxChanges,
  });
  final List<Finding> findings;
  final bool blocked;
  final bool approvalRequired;
  final int changedCount;
  final int maxChanges;

  factory GuardReport.fromJson(Map<String, Object?> j) => GuardReport(
    findings: [for (final f in j['findings'] as List) Finding.fromJson(_map(f))],
    blocked: j['blocked'] as bool,
    approvalRequired: j['approval_required'] as bool,
    changedCount: j['changed_count'] as int,
    maxChanges: j['max_changes'] as int,
  );
  Map<String, Object?> toJson() => {
    'findings': [for (final f in findings) f.toJson()],
    'blocked': blocked,
    'approval_required': approvalRequired,
    'changed_count': changedCount,
    'max_changes': maxChanges,
  };
}

/// §4.23 Pending（承認待ち1件。`approval.created` の data も同じ）。
class Pending {
  const Pending({
    required this.id,
    required this.at,
    required this.expiresAt,
    required this.expiresInSecs,
    required this.source,
    required this.method,
    required this.command,
    required this.summary,
    required this.keyboardUid,
    required this.changedCount,
    required this.changes,
    required this.findings,
    this.macro,
  });
  final String id;
  final String at;
  final String expiresAt;

  /// このメッセージを作った時点の残り秒数。
  final int expiresInSecs;
  final String source;
  final String method;
  final String command;
  final String summary;
  final String keyboardUid;
  final int changedCount;
  final List<KeyDiff> changes;
  final List<Finding> findings;

  /// マクロの承認待ちのときだけ（§4.35）。
  final MacroReview? macro;

  /// 変わるキーの位置→新しい値（配列図に重ねる用）。
  Map<(int, int, int), int> get proposed => {for (final c in changes) (c.layer, c.row, c.col): c.after};

  factory Pending.fromJson(Map<String, Object?> j) => Pending(
    id: j['id'] as String,
    at: j['at'] as String,
    expiresAt: j['expires_at'] as String,
    expiresInSecs: j['expires_in_secs'] as int,
    source: j['source'] as String,
    method: j['method'] as String,
    command: j['command'] as String,
    summary: j['summary'] as String,
    keyboardUid: j['keyboard_uid'] as String,
    changedCount: j['changed_count'] as int,
    changes: [for (final c in j['changes'] as List) KeyDiff.fromJson(_map(c))],
    findings: [for (final f in j['findings'] as List) Finding.fromJson(_map(f))],
    macro: j['macro'] is Map ? MacroReview.fromJson(_map(j['macro'])) : null,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'at': at,
    'expires_at': expiresAt,
    'expires_in_secs': expiresInSecs,
    'source': source,
    'method': method,
    'command': command,
    'summary': summary,
    'keyboard_uid': keyboardUid,
    'changed_count': changedCount,
    'changes': [for (final c in changes) c.toJson()],
    'findings': [for (final f in findings) f.toJson()],
    if (macro != null) 'macro': macro!.toJson(),
  };
}

// ---------------------------------------------------------------------------
// 承認を待つマクロの要求（§4.35〜§4.37。GUI が使うのは MacroReview と approval.approve_macro）
// ---------------------------------------------------------------------------

/// MacroReview の `kind`。
abstract final class MacroReviewKind {
  static const save = 'save';
  static const delete = 'delete';
  static const test = 'test';
}

/// §4.35 MacroReview（承認画面に出す内容の全部）。
class MacroReview {
  const MacroReview({
    required this.kind,
    required this.id,
    required this.name,
    this.before,
    this.after,
    this.actions = const [],
    this.macros = const [],
    this.usedBy = const [],
    required this.digest,
  });
  final String kind;
  final String id;
  final String name;

  /// 今のファイルの全文（新規は無し。`test` はこれが実行する内容）。
  final String? before;

  /// 書く全文（`save` だけ）。
  final String? after;
  final List<ActionDetail> actions;
  final List<CalledMacro> macros;
  final List<String> usedBy;

  /// 表示した内容のハッシュ。承認するときに返す。
  final String digest;

  factory MacroReview.fromJson(Map<String, Object?> j) => MacroReview(
    kind: j['kind'] as String,
    id: j['id'] as String,
    name: j['name'] as String,
    before: j['before'] as String?,
    after: j['after'] as String?,
    actions: [for (final a in j['actions'] as List) ActionDetail.fromJson(_map(a))],
    macros: [for (final m in j['macros'] as List) CalledMacro.fromJson(_map(m))],
    usedBy: (j['used_by'] as List).cast<String>(),
    digest: j['digest'] as String,
  );
  Map<String, Object?> toJson() => {
    'kind': kind,
    'id': id,
    'name': name,
    if (before != null) 'before': before,
    if (after != null) 'after': after,
    'actions': [for (final a in actions) a.toJson()],
    'macros': [for (final m in macros) m.toJson()],
    'used_by': usedBy,
    'digest': digest,
  };
}

/// §4.23 `approval.list` の result。
class ApprovalListResult {
  const ApprovalListResult(this.pending);
  final List<Pending> pending;
  factory ApprovalListResult.fromJson(Map<String, Object?> j) =>
      ApprovalListResult([for (final p in j['pending'] as List) Pending.fromJson(_map(p))]);
  Map<String, Object?> toJson() => {
    'pending': [for (final p in pending) p.toJson()],
  };
}

/// 承認の結末（§4.24 の `outcome`）。未知の値もそのまま持つ。
abstract final class ApprovalOutcome {
  static const approved = 'approved';
  static const rejected = 'rejected';
  static const expired = 'expired';
  static const failed = 'failed';
}

/// §4.24・§4.25 の result と §5.10 `approval.resolved` の data。
class ApprovalResolved {
  const ApprovalResolved({required this.id, required this.outcome, this.message});
  final String id;
  final String outcome;
  final String? message;
  factory ApprovalResolved.fromJson(Map<String, Object?> j) =>
      ApprovalResolved(id: j['id'] as String, outcome: j['outcome'] as String, message: j['message'] as String?);
  Map<String, Object?> toJson() => {'id': id, 'outcome': outcome, if (message != null) 'message': message};
}

/// §4.41 `no_wait` の要求が承認待ちに入ったときの result（まだ何も書いていない。GUI は使わない）。
class QueuedResult {
  const QueuedResult({required this.approvalId, required this.expiresInSecs});
  final String approvalId;
  final int expiresInSecs;
  factory QueuedResult.fromJson(Map<String, Object?> j) {
    final q = _map(j['queued']);
    return QueuedResult(approvalId: q['approval_id'] as String, expiresInSecs: q['expires_in_secs'] as int);
  }
  Map<String, Object?> toJson() => {
    'queued': {'approval_id': approvalId, 'expires_in_secs': expiresInSecs},
  };
}

/// §4.42 `approval.status` の result（GUI は使わない）。`state` は `pending` か [ApprovalOutcome] の値。
class ApprovalStatusResult {
  const ApprovalStatusResult({required this.id, required this.state, this.message, this.expiresInSecs});
  final String id;
  final String state;
  final String? message;

  /// `pending` のときだけ。
  final int? expiresInSecs;
  factory ApprovalStatusResult.fromJson(Map<String, Object?> j) => ApprovalStatusResult(
    id: j['id'] as String,
    state: j['state'] as String,
    message: j['message'] as String?,
    expiresInSecs: j['expires_in_secs'] as int?,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'state': state,
    if (message != null) 'message': message,
    if (expiresInSecs != null) 'expires_in_secs': expiresInSecs,
  };
}

/// §4.26 `history.undo_now` / `history.redo_now` の result。
class HistoryWriteResult {
  const HistoryWriteResult({required this.cursor, required this.changes, this.approvalId});
  final int cursor;
  final List<SetKeyResult> changes;
  final String? approvalId;
  factory HistoryWriteResult.fromJson(Map<String, Object?> j) => HistoryWriteResult(
    cursor: j['cursor'] as int,
    changes: [for (final c in j['changes'] as List) SetKeyResult.fromJson(_map(c))],
    approvalId: j['approval_id'] as String?,
  );
  Map<String, Object?> toJson() => {
    'cursor': cursor,
    'changes': [for (final c in changes) c.toJson()],
    if (approvalId != null) 'approval_id': approvalId,
  };
}

/// 監査ログの `result` / `approval`。未知の値もそのまま持つ。
abstract final class AuditResult {
  static const ok = 'ok';
  static const rejected = 'rejected';
  static const blocked = 'blocked';
  static const failed = 'failed';
  static const expired = 'expired';
}

/// §4.27 AuditEntry（監査ログの1行）。
class AuditEntry {
  const AuditEntry({
    required this.at,
    required this.caller,
    required this.command,
    required this.summary,
    required this.result,
    required this.approval,
    required this.changedCount,
    required this.changes,
    this.approvalId,
    this.historyId,
    this.errorCode,
    this.keyboardUid,
  });
  final String at;
  final String caller;
  final String command;
  final String summary;
  final String result;
  final String approval;
  final String? approvalId;
  final int? historyId;
  final String? errorCode;
  final String? keyboardUid;
  final int changedCount;
  final List<KeyDiff> changes;

  factory AuditEntry.fromJson(Map<String, Object?> j) => AuditEntry(
    at: j['at'] as String,
    caller: j['caller'] as String,
    command: j['command'] as String,
    summary: j['summary'] as String,
    result: j['result'] as String,
    approval: j['approval'] as String,
    approvalId: j['approval_id'] as String?,
    historyId: j['history_id'] as int?,
    errorCode: j['error_code'] as String?,
    keyboardUid: j['keyboard_uid'] as String?,
    changedCount: j['changed_count'] as int,
    changes: [for (final c in j['changes'] as List) KeyDiff.fromJson(_map(c))],
  );
  Map<String, Object?> toJson() => {
    'at': at,
    'caller': caller,
    'command': command,
    'summary': summary,
    'result': result,
    'approval': approval,
    if (approvalId != null) 'approval_id': approvalId,
    if (historyId != null) 'history_id': historyId,
    if (errorCode != null) 'error_code': errorCode,
    if (keyboardUid != null) 'keyboard_uid': keyboardUid,
    'changed_count': changedCount,
    'changes': [for (final c in changes) c.toJson()],
  };
}

/// §4.27 `audit.list` の result（`entries` は古い順）。
class AuditListResult {
  const AuditListResult(this.entries);
  final List<AuditEntry> entries;
  factory AuditListResult.fromJson(Map<String, Object?> j) =>
      AuditListResult([for (final e in j['entries'] as List) AuditEntry.fromJson(_map(e))]);
  Map<String, Object?> toJson() => {
    'entries': [for (final e in entries) e.toJson()],
  };
}

/// `guardrail_blocked` の `error.data`（§4.22）。
class GuardrailData {
  const GuardrailData(this.findings);
  final List<Finding> findings;
  factory GuardrailData.fromJson(Map<String, Object?> j) =>
      GuardrailData([for (final f in j['findings'] as List) Finding.fromJson(_map(f))]);
  Map<String, Object?> toJson() => {
    'findings': [for (final f in findings) f.toJson()],
  };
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
      MacroChangedEvent.eventName => MacroChangedEvent(MacroChanged.fromJson(data)),
      MacroExecutedEvent.eventName => MacroExecutedEvent(MacroExecuted.fromJson(data)),
      ActionChangedEvent.eventName => ActionChangedEvent(ActionChanged.fromJson(data)),
      HistoryChangedEvent.eventName => HistoryChangedEvent(HistoryChanged.fromJson(data)),
      ApprovalCreatedEvent.eventName => ApprovalCreatedEvent(Pending.fromJson(data)),
      ApprovalResolvedEvent.eventName => ApprovalResolvedEvent(ApprovalResolved.fromJson(data)),
      AudioChangedEvent.eventName => AudioChangedEvent(AudioState.fromJson(data)),
      TrialStartedEvent.eventName => TrialStartedEvent(TrialStatus.fromJson(data)),
      TrialKeptEvent.eventName => TrialKeptEvent(TrialEnded.fromJson(data)),
      TrialRevertedEvent.eventName => TrialRevertedEvent(TrialEnded.fromJson(data)),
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

/// §5.5
class MacroChangedEvent extends IpcEvent {
  const MacroChangedEvent(this.change);
  static const eventName = 'macro.changed';
  final MacroChanged change;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => change.toJson();
}

/// §5.6
class MacroExecutedEvent extends IpcEvent {
  const MacroExecutedEvent(this.result);
  static const eventName = 'macro.executed';
  final MacroExecuted result;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => result.toJson();
}

/// §5.7
class ActionChangedEvent extends IpcEvent {
  const ActionChangedEvent(this.change);
  static const eventName = 'action.changed';
  final ActionChanged change;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => change.toJson();
}

/// §5.8
class HistoryChangedEvent extends IpcEvent {
  const HistoryChangedEvent(this.change);
  static const eventName = 'history.changed';
  final HistoryChanged change;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => change.toJson();
}

/// §5.9
class ApprovalCreatedEvent extends IpcEvent {
  const ApprovalCreatedEvent(this.pending);
  static const eventName = 'approval.created';
  final Pending pending;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => pending.toJson();
}

/// §5.10
class ApprovalResolvedEvent extends IpcEvent {
  const ApprovalResolvedEvent(this.resolved);
  static const eventName = 'approval.resolved';
  final ApprovalResolved resolved;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => resolved.toJson();
}

/// §5.12
class TrialStartedEvent extends IpcEvent {
  const TrialStartedEvent(this.status);
  static const eventName = 'trial.started';
  final TrialStatus status;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => status.toJson();
}

/// §5.13
class TrialKeptEvent extends IpcEvent {
  const TrialKeptEvent(this.ended);
  static const eventName = 'trial.kept';
  final TrialEnded ended;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => ended.toJson();
}

/// §5.14
class TrialRevertedEvent extends IpcEvent {
  const TrialRevertedEvent(this.ended);
  static const eventName = 'trial.reverted';
  final TrialEnded ended;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => ended.toJson();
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
  static const vialModeSet = 'vial_mode.set';
  static const keyboardGet = 'keyboard.get';
  static const keymapGet = 'keymap.get';
  static const keymapSetKey = 'keymap.set_key';
  static const keymapApply = 'keymap.apply';
  static const macroList = 'macro.list';
  static const macroGet = 'macro.get';
  static const macroPlan = 'macro.plan';
  static const macroApply = 'macro.apply';
  static const macroTest = 'macro.test';
  static const actionList = 'action.list';
  static const actionGet = 'action.get';
  static const actionPlan = 'action.plan';
  static const actionApply = 'action.apply';
  static const historyList = 'history.list';
  static const historyGet = 'history.get';
  static const historyUndo = 'history.undo';
  static const historyRedo = 'history.redo';
  static const historyGoto = 'history.goto';
  static const historyUndoNow = 'history.undo_now';
  static const historyRedoNow = 'history.redo_now';
  static const approvalList = 'approval.list';
  static const approvalApprove = 'approval.approve';
  static const approvalReject = 'approval.reject';
  static const approvalStatus = 'approval.status';
  static const auditList = 'audit.list';
  static const bundleExport = 'bundle.export';
  static const bundleInspect = 'bundle.inspect';
  static const bundleImport = 'bundle.import';
  static const actionCreate = 'action.create';
  // アプリ別音量（§4.32〜§4.34）
  static const audioList = 'audio.list';
  static const audioSetVolume = 'audio.set_volume';
  static const audioSetMute = 'audio.set_mute';

  // 承認を待つマクロの要求（§4.35〜§4.37）
  static const macroRequestApply = 'macro.request_apply';
  static const macroRequestTest = 'macro.request_test';
  static const approvalApproveMacro = 'approval.approve_macro';

  // 試し打ち（§4.38〜§4.40）
  static const trialGet = 'trial.get';
  static const trialKeep = 'trial.keep';
  static const trialRevert = 'trial.revert';
}

// ---------------------------------------------------------------------------
// アプリ別音量（§4.32〜§4.34・§5.11）
// ---------------------------------------------------------------------------

/// 再生中のアプリ1つ。同じアプリの複数の再生はまとめてある。
class AudioApp {
  const AudioApp({
    required this.id,
    required this.name,
    required this.volume,
    required this.muted,
    required this.streams,
  });

  /// OS に依存しない論理名。
  final String id;
  final String name;

  /// 音量の %（100 を超えることがある）。
  final int volume;
  final bool muted;

  /// まとめた再生の数。
  final int streams;

  AudioApp copyWith({int? volume, bool? muted}) =>
      AudioApp(id: id, name: name, volume: volume ?? this.volume, muted: muted ?? this.muted, streams: streams);

  factory AudioApp.fromJson(Map<String, Object?> j) => AudioApp(
    id: j['id'] as String,
    name: j['name'] as String,
    volume: j['volume'] as int,
    muted: j['muted'] as bool,
    streams: j['streams'] as int,
  );
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'volume': volume, 'muted': muted, 'streams': streams};
}

/// `audio.list` の result と `audio.changed` の data。
class AudioState {
  const AudioState({required this.apps, this.error});
  final List<AudioApp> apps;

  /// 一覧を読めなかった理由（イベントだけ）。
  final IpcError? error;

  factory AudioState.fromJson(Map<String, Object?> j) => AudioState(
    apps: [for (final a in j['apps'] as List) AudioApp.fromJson(_map(a))],
    error: j['error'] is Map ? IpcError.fromJson(_map(j['error'])) : null,
  );
  Map<String, Object?> toJson() => {
    'apps': [for (final a in apps) a.toJson()],
    if (error != null) 'error': error!.toJson(),
  };
}

/// §5.11
class AudioChangedEvent extends IpcEvent {
  const AudioChangedEvent(this.state);
  static const eventName = 'audio.changed';
  final AudioState state;
  @override
  String get name => eventName;
  @override
  Map<String, Object?> get data => state.toJson();
}
