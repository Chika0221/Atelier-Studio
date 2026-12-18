// 偽のデーモン（DaemonApi）で、接続状態ごとの表示と「キーを選ぶ → キーコードを選ぶ → 書き込む」を確かめる。
import 'dart:async';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/connection_file.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class FakeDaemon implements DaemonApi {
  FakeDaemon(this.keyboard, {this.keymap});

  KeyboardStatus keyboard;
  KeymapData? keymap;
  final calls = <(String, Map<String, Object?>)>[];
  final _events = StreamController<IpcEvent>.broadcast();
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

  testWidgets('キーマップを表示し、1キー選んで書き込む', (tester) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kbInfo),
      keymap: _keymap(),
    );
    await _pumpApp(tester, () async => fake);

    expect(find.text('Test Board'), findsWidgets);
    expect(find.text('レイヤー 0'), findsOneWidget);
    expect(find.text('レイヤー 1'), findsOneWidget);
    // 知らないキーコードは 16 進で表示（壊さない）
    expect(find.text('0x7E00'), findsOneWidget);

    // キー (0,0) = A を選ぶ
    await tester.tap(find.byTooltip('(0, 0)  KC_A'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('選択中のキー'), findsOneWidget);

    // Esc を検索して選ぶ
    await tester.enterText(find.byType(SearchBar), 'escape');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('KC_ESCAPE\n0x0029'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('キーボードに書き込みますか？'), findsOneWidget);

    await tester.tap(find.text('書き込む'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    final setCalls = fake.calls.where((c) => c.$1 == IpcMethods.keymapSetKey).toList();
    expect(setCalls.length, 1);
    expect(setCalls.single.$2, {'layer': 0, 'row': 0, 'col': 0, 'keycode': 0x29, 'expected': 0x04});
    expect(find.textContaining('書き込みました'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_ESCAPE'), findsOneWidget);

    // レイヤー 1 に切り替えると ▽（透過）が並ぶ
    await tester.tap(find.text('レイヤー 1'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byTooltip('(0, 1)  KC_TRNS'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('食い違い（conflict）なら読み直す', (tester) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kbInfo),
      keymap: _keymap(),
    );
    await _pumpApp(tester, () async => fake);
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await tester.pump(const Duration(milliseconds: 600));

    // その間に Vial で (0,1) が C に変えられた
    fake.keymap = fake.keymap!.withKey(0, 0, 1, 0x06);
    await tester.tap(find.byTooltip('KC_A\n0x0004'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('書き込む'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.textContaining('先に変更されていました'), findsOneWidget);
    expect(find.byTooltip('(0, 1)  KC_C'), findsOneWidget);
    expect(fake.calls.where((c) => c.$1 == IpcMethods.keymapGet).length, 2);
    await _unmount(tester);
  });
}
