// 偽のデーモン（DaemonApi）で、接続状態ごとの表示と「キーを選ぶ → キーコードを選ぶ（下書き）→ ［適用］」を確かめる。
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:atelier_studio/app/app_icons.dart';
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/connection_file.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/data/daemon_launcher.dart';
import 'package:atelier_studio/features/keymap/keymap_history.dart';
import 'package:atelier_studio/features/keymap/widgets/keyboard_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../support/menu.dart';

class FakeDaemon implements DaemonApi {
  FakeDaemon(this.keyboard, {this.keymap});

  KeyboardStatus keyboard;
  KeymapData? keymap;
  KeyboardStatus? _beforeVial;
  final calls = <(String, Map<String, Object?>)>[];

  /// この位置への書き込みだけ読み直しが合わない（途中失敗の再現）。
  ({int layer, int row, int col})? failAt;
  final _events = StreamController<IpcEvent>.broadcast();

  /// true なら history.* に答える（偽の履歴。false なら未対応のデーモンの振る舞い）。
  bool historyEnabled = false;
  final _history = <({int id, KeymapState before, KeymapState after})>[];

  /// 現在地（0 = 一番古い項目より前）。
  int cursor = 0;

  KeymapState _state(KeymapData k) => KeymapState(
    layers: k.layers,
    rows: k.rows,
    cols: k.cols,
    keymap: [
      for (final l in k.keymap)
        [
          for (final r in l) [...r],
        ],
    ],
  );

  HistorySummary _summary(({int id, KeymapState before, KeymapState after}) e) {
    final diff = diffStates(e.before, e.after);
    return HistorySummary(
      id: e.id,
      at: '2026-12-19T12:00:00+09:00',
      source: HistorySource.gui,
      target: 'keymap',
      summary: '${diff.length} キー',
      changedCount: diff.length,
      changes: diff,
    );
  }

  Object? _historyRequest(String method, Map<String, Object?> params) {
    HistoryMoveResult move(int to, {HistorySummary? entry}) {
      final at = to == 0 ? _history.first.before : _history.firstWhere((e) => e.id == to).after;
      return HistoryMoveResult(cursor: to, keymap: at, entry: entry);
    }

    int idx(int pos) => pos == 0 ? -1 : _history.indexWhere((e) => e.id == pos);
    switch (method) {
      case IpcMethods.historyList:
        return HistoryListResult(
          keyboardUid: _kbInfo.keyboardUid,
          cursor: cursor,
          entries: [for (final e in _history) _summary(e)],
        ).toJson();
      case IpcMethods.historyGet:
        final e = _history.firstWhere((e) => e.id == params['id']);
        return HistoryGetResult(
          HistoryEntry(
            id: e.id,
            at: '2026-12-19T12:00:00+09:00',
            source: HistorySource.gui,
            target: 'keymap',
            summary: _summary(e).summary,
            before: e.before.toJson(),
            after: e.after.toJson(),
          ),
        ).toJson();
      case IpcMethods.historyUndo:
        final i = idx(cursor);
        if (i < 0) throw const IpcError(IpcError.notFound, 'nothing to undo');
        return move(i == 0 ? 0 : _history[i - 1].id, entry: _summary(_history[i])).toJson();
      case IpcMethods.historyRedo:
        final i = idx(cursor) + 1;
        if (i >= _history.length) throw const IpcError(IpcError.notFound, 'nothing to redo');
        return move(_history[i].id, entry: _summary(_history[i])).toJson();
      case IpcMethods.historyGoto:
        final pos = params['id'] as int;
        if (pos != 0 && idx(pos) < 0) throw const IpcError(IpcError.notFound, 'no such position');
        return move(pos).toJson();
    }
    throw IpcError(IpcError.unknownMethod, method);
  }

  /// 適用を履歴に残す（Redo 側は捨てる）。
  void _record(KeymapData before, [int? gotoPos]) {
    if (!historyEnabled || before.keymap.toString() == keymap!.keymap.toString()) return;
    // 書いた結果がその位置の状態と同じなら、足さずに現在地を動かす（goto）
    if (gotoPos != null) {
      final at = gotoPos == 0 ? _history.first.before : _history.firstWhere((e) => e.id == gotoPos).after;
      if (jsonEncode(at.toJson()) == jsonEncode(_state(keymap!).toJson())) {
        cursor = gotoPos;
        emit(HistoryChangedEvent(HistoryChanged(keyboardUid: _kbInfo.keyboardUid, cursor: cursor)));
        return;
      }
    }
    final i = _history.indexWhere((e) => e.id == cursor);
    if (i + 1 < _history.length) _history.removeRange(i + 1, _history.length);
    final id = (_history.isEmpty ? 0 : _history.last.id) + 1;
    _history.add((id: id, before: _state(before), after: _state(keymap!)));
    cursor = id;
    emit(HistoryChangedEvent(HistoryChanged(keyboardUid: _kbInfo.keyboardUid, cursor: cursor)));
  }

  void emit(IpcEvent e) => _events.add(e);
  final _done = Completer<void>();

  @override
  Stream<IpcEvent> get events => _events.stream;
  @override
  Future<void> get done => _done.future;
  @override
  String get daemonVersion => '0.1.0';
  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    calls.add((method, params));
    if (method.startsWith('history.')) {
      if (!historyEnabled) throw IpcError(IpcError.unknownMethod, method);
      return _historyRequest(method, params) as Object;
    }
    switch (method) {
      case IpcMethods.keyboardGet:
        return keyboard.toJson();
      case IpcMethods.vialModeSet:
        final active = params['active'] as bool;
        if (active) emit(const VialModeChanged(VialMode(active: true)));
        if (active) _beforeVial = keyboard;
        keyboard = active
            ? const KeyboardStatus(state: KeyboardState.closedByVialMode, wireStatus: 'closed_by_vial_mode')
            : _beforeVial!;
        emit(KeyboardChanged(keyboard));
        if (!active) emit(const VialModeChanged(VialMode(active: false)));
        return VialMode(active: active).toJson();
      case IpcMethods.diagnosticsGet:
        return const Diagnostics(
          hid: Check(status: 'ok'),
          audio: Check(status: 'ok'),
          udev: Check(status: 'ok'),
        ).toJson();
      case IpcMethods.keymapGet:
        if (keymap == null) throw const IpcError(IpcError.notConnected, 'no');
        return keymap!.toJson();
      case IpcMethods.keymapSetKey:
        final p = SetKeyParams.fromJson(params);
        final before = keymap!.keycodeAt(p.layer, p.row, p.col);
        if (before != p.expected) throw const IpcError(IpcError.conflict, 'conflict');
        final beforeAll = keymap!;
        keymap = keymap!.withKey(p.layer, p.row, p.col, p.keycode);
        _record(beforeAll);
        return SetKeyResult(
          layer: p.layer,
          row: p.row,
          col: p.col,
          before: before,
          after: p.keycode,
          written: true,
        ).toJson();
      case IpcMethods.keymapApply:
        final p = ApplyParams.fromJson(params);
        final beforeAll = keymap!;
        final conflicts = [
          for (final c in p.changes)
            if (keymap!.keycodeAt(c.layer, c.row, c.col) != c.expected)
              KeyConflict(
                layer: c.layer,
                row: c.row,
                col: c.col,
                expected: c.expected,
                actual: keymap!.keycodeAt(c.layer, c.row, c.col),
              ),
        ];
        if (conflicts.isNotEmpty) {
          throw IpcError(IpcError.conflict, 'conflict', ApplyConflictData(conflicts: conflicts).toJson());
        }
        final done = <SetKeyResult>[];
        for (final c in p.changes) {
          final before = keymap!.keycodeAt(c.layer, c.row, c.col);
          if (failAt == (layer: c.layer, row: c.row, col: c.col)) {
            throw IpcError(
              IpcError.verifyFailed,
              'verify',
              ApplyPartialData(
                applied: done,
                failed: KeyLocation(layer: c.layer, row: c.row, col: c.col),
              ).toJson(),
            );
          }
          keymap = keymap!.withKey(c.layer, c.row, c.col, c.keycode);
          final r = SetKeyResult(
            layer: c.layer,
            row: c.row,
            col: c.col,
            before: before,
            after: c.keycode,
            written: before != c.keycode,
          );
          done.add(r);
          if (r.written) {
            emit(KeymapChangedEvent(KeyChanged(layer: c.layer, row: c.row, col: c.col, keycode: c.keycode)));
          }
        }
        _record(beforeAll, p.historyGoto);
        return ApplyResult(changes: done).toJson();
    }
    throw IpcError(IpcError.unknownMethod, method);
  }
}

const _kbInfo = KeyboardInfo(
  name: 'Test Board',
  vendorId: 0xFEED,
  productId: 1,
  path: '/dev/hidraw7',
  viaProtocol: 9,
  vialProtocol: 6,
  keyboardUid: '1122334455667788',
);

KeymapData _keymap() => const KeymapData(
  layers: 2,
  rows: 1,
  cols: 3,
  keycodeVersion: 6,
  layout: KeyboardLayout(
    keys: [
      LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
      LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
      LayoutKey(row: 0, col: 2, x: 2, y: 0, w: 1.5, h: 1),
    ],
    labels: [],
    choices: [],
  ),
  keymap: [
    [
      [0x04, 0x05, 0x7E00],
    ],
    [
      [0x01, 0x01, 0x01],
    ],
  ],
);

/// 50 キー相当の確認用に、レイヤー数だけ増やしたキーマップ。
KeymapData _layered(int layers) {
  final base = _keymap();
  return KeymapData(
    layers: layers,
    rows: base.rows,
    cols: base.cols,
    keycodeVersion: base.keycodeVersion,
    layout: base.layout,
    keymap: [base.keymap[0], for (var i = 1; i < layers; i++) base.keymap[1]],
  );
}

class _NoLauncher implements DaemonLauncher {
  const _NoLauncher();
  @override
  Future<void> launch() async => throw const DaemonLaunchException('テストでは起動しません');
}

Future<void> _pumpApp(WidgetTester tester, DaemonConnector connector) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        daemonConnectorProvider.overrideWithValue(connector),
        // 本物のデーモンを起動しない
        daemonLauncherProvider.overrideWithValue(const _NoLauncher()),
      ],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  // LoadingIndicator は回り続けるので pumpAndSettle は使わない
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _unmount(WidgetTester tester) async {
  // ProviderScope を捨てて再接続のタイマーを止める
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

void main() {
  testWidgets('デーモンが動いていないときの案内', (tester) async {
    await _pumpApp(tester, () async => throw const ConnectionFileMissing('/tmp/x/daemon.json'));
    expect(find.text('デーモンが動いていません'), findsOneWidget);
    expect(find.textContaining('cargo run -p atelier-daemon'), findsOneWidget);
    expect(find.text('再試行'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('キーボードが見つからないときの案内', (tester) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found', message: '見つかりません'),
    );
    await _pumpApp(tester, () async => fake);
    expect(find.text('Vial キーボードが見つかりません'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('権限が無いときは udev の入れ方を出す', (tester) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.permissionDenied, wireStatus: 'permission_denied'),
    );
    await _pumpApp(tester, () async => fake);
    expect(find.text('キーボードを開く権限がありません'), findsOneWidget);
    expect(find.textContaining('59-atelier.rules'), findsWidgets);
    await _unmount(tester);
  });

  Future<FakeDaemon> connectedApp(WidgetTester tester, {bool history = false}) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kbInfo),
      keymap: _keymap(),
    )..historyEnabled = history;
    await _pumpApp(tester, () async => fake);
    return fake;
  }

  Future<void> settle(WidgetTester tester, [int n = 5]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  /// キーを選び、キーコードを検索して選ぶ（下書きに入る）。
  Future<void> pick(WidgetTester tester, String keyTooltip, String query, String entryTooltip) async {
    await tester.tap(find.byTooltip(keyTooltip));
    await settle(tester, 4);
    await tester.enterText(find.byType(SearchBar), query);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip(entryTooltip));
    await settle(tester, 4);
  }

  List<(String, Map<String, Object?>)> writes(FakeDaemon fake) =>
      fake.calls.where((c) => c.$1 == IpcMethods.keymapApply || c.$1 == IpcMethods.keymapSetKey).toList();

  testWidgets('キーコードを選ぶと下書きに入り、［適用］でまとめて書き込む', (tester) async {
    final fake = await connectedApp(tester);

    expect(find.text('Test Board'), findsWidgets);
    expect(find.text('レイヤー 0'), findsOneWidget);
    expect(find.text('レイヤー 1'), findsOneWidget);
    // 知らないキーコードは 16 進で表示（壊さない）
    expect(find.text('0x7E00'), findsOneWidget);

    // (0,0) = A → Esc。確認ダイアログは出ず、書き込みも起きない
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    expect(find.text('キーボードに書き込みますか？'), findsNothing);
    expect(writes(fake), isEmpty);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    expect(find.text('未適用 1 キー'), findsOneWidget);

    // (0,1) = B → C
    await pick(tester, '(0, 1)  KC_B', 'KC_C', 'KC_C\n0x0006');
    expect(find.text('未適用 2 キー'), findsOneWidget);

    await tester.tap(find.text('適用'));
    await settle(tester);

    final w = writes(fake);
    expect(w.length, 1);
    expect(w.single.$1, IpcMethods.keymapApply);
    expect(w.single.$2, {
      'changes': [
        {'layer': 0, 'row': 0, 'col': 0, 'keycode': 0x29, 'expected': 0x04},
        {'layer': 0, 'row': 0, 'col': 1, 'keycode': 0x06, 'expected': 0x05},
      ],
    });
    expect(find.textContaining('2 キーを書き込みました'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C'), findsOneWidget);
    expect(find.textContaining('未適用 '), findsNothing);

    // レイヤー 1 に切り替えると ▽（透過）が並ぶ
    await tester.tap(find.text('レイヤー 1'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byTooltip('(0, 1)  KC_TRNS'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('Ctrl+Z / Ctrl+Shift+Z で下書きを戻す・やり直す、Ctrl+S で適用', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    // 検索欄からフォーカスを外す（キーを選び直すとショートカット用のフォーカスに戻る）
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await settle(tester, 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester, 2);
    expect(find.byTooltip('(0, 0)  KC_A'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester, 2);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    expect(writes(fake), isEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(writes(fake).length, 1);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('Esc は確認なしで下書きを破棄し、トーストの［元に戻す］で下書きに戻せる（書き込みは起きない）', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await settle(tester, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);
    expect(find.text('下書きを破棄しますか？'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('1 キーの下書きを破棄しました'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_A'), findsOneWidget);
    expect(find.textContaining('未適用 '), findsNothing);

    await tester.tap(find.text('元に戻す'));
    await settle(tester, 3);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    expect(find.text('未適用 1 キー'), findsOneWidget);
    expect(writes(fake), isEmpty);
    await _unmount(tester);
  });

  testWidgets('破棄後に実機の値が変わっていたら、今の実機に載せ直して競合として聞く', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await pick(tester, '(0, 1)  KC_B', 'KC_C', 'KC_C\n0x0006');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);

    // 破棄している間に (0,0) が外で G に、(0,1) は同じ C に変わった
    fake.keymap = fake.keymap!.withKey(0, 0, 0, 0x0A).withKey(0, 0, 1, 0x06);
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 0, keycode: 0x0A)));
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 1, keycode: 0x06)));
    await settle(tester, 3);
    expect(find.text('先に変更されています'), findsNothing);

    await tester.tap(find.text('元に戻す'));
    await settle(tester, 3);
    expect(find.text('先に変更されています'), findsOneWidget);
    await tester.tap(find.text('下書きを残す'));
    await settle(tester, 3);
    // 今の実機（0,0 = G）の上に載せ直す。0,1 は実機が同じ値になったので差分から消える
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C'), findsOneWidget);
    expect(find.text('未適用 1 キー'), findsOneWidget);
    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(writes(fake).single.$2['changes'], [
      {'layer': 0, 'row': 0, 'col': 0, 'keycode': 0x29, 'expected': 0x0A},
    ]);
    await _unmount(tester);
  });

  testWidgets('破棄後にキーボードが別の UID に替わったら、［元に戻す］で復元しない', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);

    const other = KeyboardInfo(
      name: 'Other',
      vendorId: 0xFEED,
      productId: 2,
      path: '/dev/hidraw8',
      viaProtocol: 9,
      vialProtocol: 6,
      keyboardUid: 'aaaaaaaaaaaaaaaa',
    );
    fake.emit(
      const KeyboardChanged(KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: other)),
    );
    await settle(tester, 8);
    await tester.tap(find.text('元に戻す'));
    await settle(tester, 3);
    expect(find.textContaining('キーボードが替わった'), findsOneWidget);
    expect(find.textContaining('未適用 '), findsNothing);
    expect(writes(fake), isEmpty);
    await _unmount(tester);
  });

  testWidgets('破棄後にキーボードが抜けていたら、［元に戻す］で復元しない', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);

    fake.emit(const KeyboardChanged(KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found')));
    await settle(tester);
    await tester.tap(find.text('元に戻す'));
    await settle(tester, 3);
    expect(find.textContaining('未接続'), findsWidgets);
    expect(find.textContaining('未適用 '), findsNothing);
    await _unmount(tester);
  });

  testWidgets('破棄後に新しい下書きを作っていたら、［元に戻す］で黙って上書きしない', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);
    await pick(tester, '(0, 1)  KC_B', 'KC_C', 'KC_C\n0x0006');

    await tester.tap(find.text('元に戻す'));
    await settle(tester, 3);
    expect(find.textContaining('新しい下書きがある'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C（未適用）'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_A'), findsOneWidget);
    expect(writes(fake), isEmpty);
    await _unmount(tester);
  });

  testWidgets('他の画面へ移ったあとにトーストの［元に戻す］を押しても例外にならず、戻ると下書きが見える', (tester) async {
    await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);

    await tester.tap(find.text('診断'));
    await settle(tester, 4);
    await tester.tap(find.text('元に戻す'));
    await settle(tester, 3);
    expect(tester.takeException(), isNull);

    await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('キーマップ')));
    await settle(tester, 4);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('食い違い（conflict）なら何も書かれず、読み直してどちらを残すか聞く', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 1)  KC_B', 'KC_A', 'KC_A\n0x0004');

    // その間に Vial で (0,1) が C に変えられた（イベントは来ない）
    fake.keymap = fake.keymap!.withKey(0, 0, 1, 0x06);
    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(find.text('先に変更されています'), findsOneWidget);
    expect(fake.calls.where((c) => c.$1 == IpcMethods.keymapGet).length, 2);

    await tester.tap(find.text('実機の値にする'));
    await settle(tester);
    expect(find.textContaining('先に変更されていたキーがあった'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C'), findsOneWidget);
    expect(find.textContaining('未適用 '), findsNothing);
    await _unmount(tester);
  });

  testWidgets('外の変更（keymap.changed）は、下書きしていないキーなら黙って載せ直す', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');

    fake.keymap = fake.keymap!.withKey(0, 0, 1, 0x06);
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 1, keycode: 0x06)));
    await settle(tester, 3);
    expect(find.text('先に変更されています'), findsNothing);
    expect(find.byTooltip('(0, 1)  KC_C'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);

    // 下書きしたキーが外で変わったら聞く
    fake.keymap = fake.keymap!.withKey(0, 0, 0, 0x07);
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 0, keycode: 0x07)));
    await settle(tester, 3);
    expect(find.text('先に変更されています'), findsOneWidget);
    await tester.tap(find.text('下書きを残す'));
    await settle(tester, 3);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);

    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(writes(fake).single.$2['changes'], [
      {'layer': 0, 'row': 0, 'col': 0, 'keycode': 0x29, 'expected': 0x07},
    ]);
    await _unmount(tester);
  });

  testWidgets('途中で止まったら、書けた分は反映して残りを下書きに残す', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await pick(tester, '(0, 1)  KC_B', 'KC_C', 'KC_C\n0x0006');
    fake.failAt = (layer: 0, row: 0, col: 1);

    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(find.textContaining('止まりました'), findsOneWidget);
    expect(find.text('先に変更されています'), findsNothing);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C（未適用）'), findsOneWidget);
    expect(find.text('未適用 1 キー'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('下書きを持ったまま他の画面へ移ってもダイアログは出ず、戻ると下書きがそのまま見えて適用できる', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');

    await tester.tap(find.text('診断'));
    await settle(tester, 3);
    expect(find.text('未適用の変更があります'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('キーマップ')));
    await settle(tester, 4);
    expect(find.text('未適用 1 キー'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);

    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(writes(fake).length, 1);
    expect(find.text('未適用 1 キー'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('別の画面にいる間に競合が起きたら、戻ったときに競合ダイアログが出る', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.text('診断'));
    await settle(tester, 12);

    fake.keymap = fake.keymap!.withKey(0, 0, 0, 0x07);
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 0, keycode: 0x07)));
    await settle(tester, 3);
    expect(find.text('先に変更されています'), findsNothing);

    await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('キーマップ')));
    await settle(tester, 6);
    expect(find.text('先に変更されています'), findsOneWidget);
    await tester.tap(find.text('下書きを残す'));
    await settle(tester, 3);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('アプリを閉じるときは、下書きがあれば「適用 / 破棄 / キャンセル」を聞く（残してある確認）', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');

    final response = tester.binding.handleRequestAppExit();
    await settle(tester, 3);
    expect(find.text('未適用の変更があります'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await settle(tester, 3);
    expect(await response, ui.AppExitResponse.cancel);
    expect(find.text('未適用 1 キー'), findsOneWidget);

    final response2 = tester.binding.handleRequestAppExit();
    await settle(tester, 3);
    await tester.tap(find.widgetWithText(FilledButton, '適用').last);
    await settle(tester);
    expect(await response2, ui.AppExitResponse.exit);
    expect(writes(fake).length, 1);
    await _unmount(tester);
  });

  List<String> historyCalls(FakeDaemon fake) => [
    for (final c in fake.calls)
      if (c.$1.startsWith('history.')) c.$1,
  ];

  testWidgets('適用すると履歴に残り、下書きが尽きたら適用済みの履歴へ続けて戻る・進む', (tester) async {
    final fake = await connectedApp(tester, history: true);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(fake.cursor, 1);

    // 戻す先がツールチップに出る。下書きは空なので履歴へ続く（デーモンは書かない）
    await tester.tap(find.byTooltip('戻す: L0 R0C0 KC_ESCAPE → KC_A'));
    await settle(tester);
    expect(historyCalls(fake), contains(IpcMethods.historyUndo));
    expect(find.byTooltip('(0, 0)  KC_A（未適用）'), findsOneWidget);
    expect(find.textContaining('履歴の時点'), findsOneWidget);
    expect(writes(fake).length, 1);
    expect(fake.cursor, 1);

    // 進む = 現在地に戻るので下書きは空になる
    await tester.tap(find.byTooltip('やり直す: L0 R0C0 KC_A → KC_ESCAPE'));
    await settle(tester);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE'), findsOneWidget);
    expect(find.textContaining('履歴の時点'), findsNothing);
    expect(writes(fake).length, 1);
    await _unmount(tester);
  });

  testWidgets('履歴パネル: 項目が並び、クリックで下書きとして開き、［適用］で現在地が動く', (tester) async {
    final fake = await connectedApp(tester, history: true);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.text('適用'));
    await settle(tester);
    await pick(tester, '(0, 1)  KC_B', 'KC_C', 'KC_C\n0x0006');
    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(fake.cursor, 2);

    expect(find.text('L0 R0C1 KC_B → KC_C'), findsNothing);
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester);
    expect(find.text('L0 R0C0 KC_A → KC_ESCAPE'), findsOneWidget);
    expect(find.text('L0 R0C1 KC_B → KC_C'), findsOneWidget);
    expect(find.byIcon(AppIcons.play), findsOneWidget); // 現在地の印

    // 1つ目の項目の時点 = 現在地から1つ戻るので history.undo。下書きとして開くだけ
    await tester.tap(find.text('L0 R0C0 KC_A → KC_ESCAPE'));
    await settle(tester);
    expect(historyCalls(fake), contains(IpcMethods.historyUndo));
    expect(find.byTooltip('(0, 1)  KC_B（未適用）'), findsOneWidget);
    expect(fake.cursor, 2);
    expect(writes(fake).length, 2);

    // ［適用］で書くと、新しい1件ではなく現在地がその位置へ動く（goto）
    await tester.tap(find.text('適用'));
    await settle(tester);
    expect(writes(fake).last.$2['history_goto'], 1);
    expect(fake.cursor, 1);
    expect(fake._history.length, 2, reason: 'Redo 側は残る');
    await _unmount(tester);
  });

  Future<void> resize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    await settle(tester, 3);
  }

  Size rectSize(WidgetTester tester, Finder f) => tester.getSize(f);

  testWidgets('L 字: 未選択では右と下が閉じて配列図が広く、選ぶと右（詳細タブ）と下が開く', (tester) async {
    await connectedApp(tester);
    await resize(tester, const Size(880, 640));
    expect(find.byKey(const ValueKey('keymap-right')), findsNothing);
    expect(find.byKey(const ValueKey('keymap-bottom')), findsNothing);
    expect(find.text('変えたいキーを選んでください'), findsNothing);
    final wide = tester.getSize(find.byType(KeyboardView));

    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester);
    expect(find.byKey(const ValueKey('keymap-right')), findsOneWidget);
    expect(find.byKey(const ValueKey('keymap-bottom')), findsOneWidget);
    expect(find.text('キーの詳細'), findsOneWidget);
    expect(find.text('選択中のキー'), findsOneWidget);
    expect(find.byType(SearchBar), findsOneWidget);
    expect(rectSize(tester, find.byKey(const ValueKey('keymap-right'))).width, greaterThanOrEqualTo(280));
    final narrow = tester.getSize(find.byType(KeyboardView));
    expect(narrow.width, lessThan(wide.width), reason: '配列図は左上に縮む');
    expect(narrow.height, lessThan(wide.height));

    // 選択をやめると閉じる（履歴は開いていない）
    await tester.tap(find.text('選択をやめる'));
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('keymap-right')), findsNothing);
    expect(find.byKey(const ValueKey('keymap-bottom')), findsNothing);
    await _unmount(tester);
  });

  testWidgets('L 字: 動きを減らす設定では即時に開く', (tester) async {
    await connectedApp(tester);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await tester.pump();
    await tester.pump();
    expect(rectSize(tester, find.byKey(const ValueKey('keymap-right'))).width, greaterThanOrEqualTo(280));
    expect(find.byKey(const ValueKey('keymap-bottom')), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('L 字: 履歴ボタンで右だけ開いて履歴タブ。もう一度で閉じる', (tester) async {
    await connectedApp(tester, history: true);
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('keymap-right')), findsOneWidget);
    expect(find.byKey(const ValueKey('keymap-bottom')), findsNothing);
    expect(find.byType(SearchBar), findsNothing);
    expect(find.text('まだ適用した変更はありません。［適用］するとここに残り、Ctrl+Z で戻せます'), findsOneWidget);

    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('keymap-right')), findsNothing);
    await _unmount(tester);
  });

  testWidgets('L 字: 履歴を開いたままキーを選ぶと詳細タブ、選択をやめると履歴が残る。閉じていたら閉じる', (tester) async {
    await connectedApp(tester, history: true);
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester, 8);
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    expect(find.text('選択中のキー'), findsOneWidget);
    expect(find.byKey(const ValueKey('keymap-bottom')), findsOneWidget);

    await tester.tap(find.text('選択をやめる'));
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('keymap-bottom')), findsNothing);
    expect(find.byKey(const ValueKey('keymap-right')), findsOneWidget);
    expect(find.text('選択中のキー'), findsNothing);
    expect(find.textContaining('まだ適用した変更はありません'), findsOneWidget);

    // 履歴を閉じてから選んで、やめると閉じる
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester, 8);
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    await tester.tap(find.text('選択をやめる'));
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('keymap-right')), findsNothing);
    await _unmount(tester);
  });

  testWidgets('L 字: キー選択中にタブで履歴へ切り替えると、選択をやめても履歴が残る', (tester) async {
    await connectedApp(tester, history: true);
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    await tester.tap(find.text('履歴'));
    await settle(tester);
    expect(find.text('選択中のキー'), findsNothing);
    await tester.tap(find.text('キーの詳細'));
    await settle(tester);
    await tester.tap(find.text('選択をやめる'));
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('keymap-right')), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('L 字: 履歴タブのホバーで配列図に差分が重なり、クリックで下書きとして開く', (tester) async {
    final fake = await connectedApp(tester, history: true);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.text('適用'));
    await settle(tester);
    await tester.tap(find.text('選択をやめる'));
    await settle(tester, 8);
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester, 8);

    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('L0 R0C0 KC_A → KC_ESCAPE')));
    await settle(tester, 3);
    expect(find.byTooltip('(0, 0)  KC_A → KC_ESCAPE（履歴）'), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await settle(tester, 3);
    expect(find.byTooltip('(0, 0)  KC_A → KC_ESCAPE（履歴）'), findsNothing);

    await tester.tap(find.text('最初の状態').last);
    await settle(tester);
    expect(historyCalls(fake), contains(IpcMethods.historyUndo));
    expect(find.byTooltip('(0, 0)  KC_A（未適用）'), findsOneWidget, reason: '最初の状態を下書きとして開いた');
    await _unmount(tester);
  });

  for (final size in const [Size(880, 640), Size(1120, 760)]) {
    testWidgets('L 字: ${size.width.toInt()}x${size.height.toInt()} で選択・履歴・選択中の履歴でも溢れない', (tester) async {
      await connectedApp(tester, history: true);
      await resize(tester, size);
      await tester.tap(find.byTooltip('(0, 0)  KC_A'));
      await settle(tester, 8);
      expect(find.byKey(const ValueKey('keymap-bottom')), findsOneWidget);
      await tester.tap(find.text('履歴'));
      await settle(tester, 8);
      await tester.tap(find.text('キーの詳細'));
      await settle(tester, 8);
      await tester.tap(find.text('選択をやめる'));
      await settle(tester, 8);
      // 履歴タブへ切り替えていたので、右の部分は履歴のまま残る。閉じてから、履歴ボタンで開き直す
      await chooseMenu(tester, 'menu-view', 'menu-history');
      await settle(tester, 8);
      await chooseMenu(tester, 'menu-view', 'menu-history');
      await settle(tester, 8);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }

  Future<void> layeredApp(WidgetTester tester, int layers, Size size) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kbInfo),
      keymap: _layered(layers),
    );
    await _pumpApp(tester, () async => fake);
    await resize(tester, size);
  }

  Finder layerTab(int i) => find.byKey(ValueKey('keymap-layer-$i'));
  final applyBar = find.byKey(const ValueKey('keymap-apply-bar'));
  final innerCorner = find.byKey(const ValueKey('keymap-inner-corner'));

  void expectTabsBesideBar(WidgetTester tester, int layers) {
    final bar = tester.getRect(applyBar);
    for (var i = 0; i < layers; i++) {
      final tab = tester.getRect(layerTab(i));
      expect(tab.right, lessThanOrEqualTo(bar.left), reason: 'レイヤー $i が適用バーに重なる・切れる');
      expect(tab.left, greaterThanOrEqualTo(0));
      expect(layerTab(i).hitTestable(), findsOneWidget);
    }
    expect(bar.right, lessThanOrEqualTo(tester.getRect(find.byKey(const ValueKey('keymap-right'))).left));
  }

  for (final size in const [Size(880, 640), Size(1120, 760), Size(1232, 743)]) {
    testWidgets('${size.width.toInt()}x${size.height.toInt()}: キー選択中も 4 レイヤーのタブが適用バーと重ならない', (tester) async {
      await layeredApp(tester, 4, size);
      await tester.tap(find.byTooltip('(0, 0)  KC_A'));
      await settle(tester, 8);
      expectTabsBesideBar(tester, 4);
      expect(tester.takeException(), isNull);

      // 変更ありでも同じ。件数は必ず見える
      final tabs = [for (var i = 0; i < 4; i++) tester.getRect(layerTab(i))];
      await tester.tap(find.byTooltip('KC_C\n0x0006'));
      await settle(tester, 8);
      expectTabsBesideBar(tester, 4);
      expect([for (var i = 0; i < 4; i++) tester.getRect(layerTab(i))], tabs, reason: '下書きの有無でタブは変わらない');
      expect(find.descendant(of: applyBar, matching: find.textContaining('1 キー')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }

  testWidgets('狭いときのタブは数字だけで、Tooltip は「レイヤー n」', (tester) async {
    await layeredApp(tester, 4, const Size(880, 640));
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    expect(find.text('レイヤー 1'), findsNothing);
    await tester.tap(find.byTooltip('レイヤー 1'));
    await settle(tester);
    expect(find.byTooltip('(0, 0)  KC_TRNS'), findsOneWidget);
    await _unmount(tester);
  });

  /// レイヤーのタブの、いま描かれている色と幅。
  (Color, double) tabLook(WidgetTester tester, int i) {
    final container = find.descendant(of: layerTab(i), matching: find.byType(AnimatedContainer));
    final box = find.descendant(of: container, matching: find.byType(DecoratedBox));
    final decoration = tester.widget<DecoratedBox>(box.first).decoration as BoxDecoration;
    return (decoration.color!, tester.getSize(container).width);
  }

  for (final compact in const [false, true]) {
    final kind = compact ? '数字だけのタブ' : '全文のタブ';

    Future<void> tabsApp(WidgetTester tester) async {
      await layeredApp(tester, 4, compact ? const Size(880, 640) : const Size(1280, 900));
      if (compact) {
        await tester.tap(find.byTooltip('(0, 0)  KC_A'));
        await settle(tester, 8);
      }
      expect(find.text('レイヤー 1'), compact ? findsNothing : findsOneWidget);
    }

    testWidgets('$kind: レイヤーを切り替えると新旧のタブの色と幅が途中の値を通る', (tester) async {
      await tabsApp(tester);
      final before = [tabLook(tester, 0), tabLook(tester, 1)];
      await tester.tap(layerTab(1));
      await tester.pump();
      final frames = <List<(Color, double)>>[];
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        frames.add([tabLook(tester, 0), tabLook(tester, 1)]);
      }
      await settle(tester);
      final after = [tabLook(tester, 0), tabLook(tester, 1)];
      // 選択の見た目が入れ替わる
      expect(after, [before[1], before[0]]);
      for (var tab = 0; tab < 2; tab++) {
        expect(
          frames.any((f) => f[tab].$1 != before[tab].$1 && f[tab].$1 != after[tab].$1),
          isTrue,
          reason: 'レイヤー $tab の色が途中の値にならない',
        );
        expect(
          frames.any((f) => f[tab].$2 != before[tab].$2 && f[tab].$2 != after[tab].$2),
          isTrue,
          reason: 'レイヤー $tab の幅が途中の値にならない',
        );
      }
      await _unmount(tester);
    });

    testWidgets('$kind: 動きを減らす設定ではレイヤーが即時に切り替わる', (tester) async {
      await tabsApp(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pump();
      final before = [tabLook(tester, 0), tabLook(tester, 1)];
      await tester.tap(layerTab(1));
      await tester.pump();
      await tester.pump();
      expect([tabLook(tester, 0), tabLook(tester, 1)], [before[1], before[0]]);
      await _unmount(tester);
    });
  }

  testWidgets('880x640・文字 1.3 倍でも溢れない', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await layeredApp(tester, 4, const Size(880, 640));
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    expectTabsBesideBar(tester, 4);
    await tester.tap(find.byTooltip('KC_C\n0x0006'));
    await settle(tester, 8);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('レイヤーが多いときは横スクロールになり、選択中のタブが見える位置に残る', (tester) async {
    await layeredApp(tester, 32, const Size(1232, 743));
    await tester.ensureVisible(layerTab(31));
    await settle(tester);
    await tester.tap(layerTab(31));
    await settle(tester);
    await settle(tester);
    // キーを選ぶと幅が縮む
    await tester.tap(find.byTooltip('(0, 0)  KC_TRNS'));
    await settle(tester, 8);
    expect(layerTab(31).hitTestable(), findsOneWidget);
    expect(tester.getRect(layerTab(31)).right, lessThanOrEqualTo(tester.getRect(applyBar).left));
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('下の格子は 1232x743 でタイルが 3 段以上完全に見え、検索語は消せる', (tester) async {
    await layeredApp(tester, 4, const Size(1232, 743));
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    final grid = find.byType(GridView);
    final area = tester.getRect(grid);
    final tiles = find.descendant(of: grid, matching: find.byType(Tooltip));
    final rows = <double>{
      for (var i = 0; i < tiles.evaluate().length; i++)
        if (tester.getRect(tiles.at(i)).bottom <= area.bottom) tester.getRect(tiles.at(i)).top,
    };
    expect(rows.length, greaterThanOrEqualTo(3));

    await tester.enterText(find.byType(SearchBar), 'escape');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('KC_ESCAPE\n0x0029'), findsOneWidget);
    await tester.tap(find.byTooltip('検索語を消す'));
    await settle(tester);
    expect(tester.widget<SearchBar>(find.byType(SearchBar)).controller!.text, isEmpty);
    expect(find.byTooltip('KC_C\n0x0006'), findsOneWidget, reason: '分類の表示に戻る');
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('L 字: 内側の丸みはキー選択中だけある', (tester) async {
    await connectedApp(tester, history: true);
    expect(innerCorner, findsNothing);
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester, 8);
    expect(innerCorner, findsNothing, reason: '右だけ開いているときは描かない');
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await settle(tester, 8);
    final corner = tester.getRect(innerCorner);
    final right = tester.getRect(find.byKey(const ValueKey('keymap-right')));
    final bottom = tester.getRect(find.byKey(const ValueKey('keymap-bottom')));
    expect(corner.right, closeTo(right.left + 1, 0.01));
    expect(corner.bottom, closeTo(bottom.top + 1, 0.01));
    expect(corner.width, closeTo(33, 0.5));
    await tester.tap(find.text('選択をやめる'));
    await settle(tester, 8);
    expect(innerCorner, findsNothing);
    await _unmount(tester);
  });

  Future<FakeDaemon> twoAppliedThenHandEdit(WidgetTester tester) async {
    final fake = await connectedApp(tester, history: true);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.text('適用'));
    await settle(tester);
    await pick(tester, '(0, 1)  KC_B', 'KC_C', 'KC_C\n0x0006');
    await tester.tap(find.text('適用'));
    await settle(tester);
    // 手で変えた下書き
    await pick(tester, '(0, 0)  KC_ESCAPE', 'KC_D', 'KC_D\n0x0007');
    await chooseMenu(tester, 'menu-view', 'menu-history');
    await settle(tester);
    return fake;
  }

  testWidgets('手で変えた下書きがあるまま履歴の時点を開くと、確認なしで置き換え、［元に戻す］で下書きに戻せる', (tester) async {
    final fake = await twoAppliedThenHandEdit(tester);
    expect(find.text('未適用 1 キー'), findsOneWidget);

    await tester.tap(find.text('L0 R0C0 KC_A → KC_ESCAPE'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('手で変えた 1 キーの下書きを置き換えました'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_B（未適用）'), findsOneWidget);

    await tester.tap(find.text('元に戻す'));
    await settle(tester);
    expect(find.byTooltip('(0, 0)  KC_D（未適用）'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C'), findsOneWidget);
    expect(writes(fake).length, 2, reason: '書き込みは起きない');
    await _unmount(tester);
  });

  testWidgets('履歴の時点を開けなかったら、下書きを失わず置き換えのトーストも出さない', (tester) async {
    final fake = await twoAppliedThenHandEdit(tester);
    fake.historyEnabled = false;

    await tester.tap(find.text('L0 R0C0 KC_A → KC_ESCAPE'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('置き換えました'), findsNothing);
    expect(find.byTooltip('(0, 0)  KC_D（未適用）'), findsOneWidget);
    expect(find.text('未適用 1 キー'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('キーボードが抜けても下書きを残し、同じ UID が戻ったら載せ直す', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    expect(find.text('未適用 1 キー'), findsOneWidget);

    fake.emit(const KeyboardChanged(KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found')));
    await settle(tester);
    fake.emit(
      const KeyboardChanged(KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kbInfo)),
    );
    await settle(tester, 8);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE（未適用）'), findsOneWidget);
    expect(find.text('未適用 1 キー'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('別の UID のキーボードに替わったら下書きを捨てる', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');

    fake.emit(const KeyboardChanged(KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found')));
    await settle(tester);
    const other = KeyboardInfo(
      name: 'Other',
      vendorId: 0xFEED,
      productId: 2,
      path: '/dev/hidraw8',
      viaProtocol: 9,
      vialProtocol: 6,
      keyboardUid: 'aaaaaaaaaaaaaaaa',
    );
    fake.emit(
      const KeyboardChanged(KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: other)),
    );
    await settle(tester, 8);
    expect(find.textContaining('未適用 '), findsNothing);
    await _unmount(tester);
  });
}
