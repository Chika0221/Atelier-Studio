// 偽のデーモン（DaemonApi）で、接続状態ごとの表示と「キーを選ぶ → キーコードを選ぶ（下書き）→ ［適用］」を確かめる。
import 'dart:async';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/connection_file.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class FakeDaemon implements DaemonApi {
  FakeDaemon(this.keyboard, {this.keymap});

  KeyboardStatus keyboard;
  KeymapData? keymap;
  final calls = <(String, Map<String, Object?>)>[];

  /// この位置への書き込みだけ読み直しが合わない（途中失敗の再現）。
  ({int layer, int row, int col})? failAt;
  final _events = StreamController<IpcEvent>.broadcast();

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
    switch (method) {
      case IpcMethods.keyboardGet:
        return keyboard.toJson();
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
        keymap = keymap!.withKey(p.layer, p.row, p.col, p.keycode);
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

Future<void> _pumpApp(WidgetTester tester, DaemonConnector connector) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(connector)],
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

  Future<FakeDaemon> connectedApp(WidgetTester tester) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kbInfo),
      keymap: _keymap(),
    );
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

  testWidgets('Esc で確認してから下書きを捨てる', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await settle(tester, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 3);
    expect(find.text('下書きを破棄しますか？'), findsOneWidget);
    await tester.tap(find.text('破棄').last);
    await settle(tester, 3);
    expect(find.byTooltip('(0, 0)  KC_A'), findsOneWidget);
    expect(find.textContaining('未適用 '), findsNothing);
    expect(writes(fake), isEmpty);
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

  testWidgets('下書きを持ったまま他の画面へ移ろうとしたら聞く', (tester) async {
    final fake = await connectedApp(tester);
    await pick(tester, '(0, 0)  KC_A', 'escape', 'KC_ESCAPE\n0x0029');

    await tester.tap(find.text('診断'));
    await settle(tester, 3);
    expect(find.text('未適用の変更があります'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await settle(tester, 3);
    expect(find.text('未適用 1 キー'), findsOneWidget);

    await tester.tap(find.text('診断'));
    await settle(tester, 3);
    await tester.tap(find.widgetWithText(FilledButton, '適用').last);
    await settle(tester);
    expect(writes(fake).length, 1);
    expect(find.text('未適用 1 キー'), findsNothing);
    expect(find.text('未適用の変更があります'), findsNothing);
    await _unmount(tester);
  });
}
