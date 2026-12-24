// Vialモードの手動切り替え: メニューと帯の［解除］、切り替え中の読み取り専用表示、診断の表示。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/keymap/widgets/keyboard_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../support/menu.dart';
import 'app_test.dart' show FakeDaemon;

const _connected = KeyboardStatus(
  state: KeyboardState.connected,
  wireStatus: 'connected',
  keyboard: KeyboardInfo(
    name: 'Test Board',
    vendorId: 0xFEED,
    productId: 1,
    path: '/dev/hidraw7',
    viaProtocol: 9,
    vialProtocol: 6,
    keyboardUid: '1122334455667788',
  ),
);

const _keymap = KeymapData(
  layers: 1,
  rows: 1,
  cols: 1,
  keycodeVersion: 6,
  layout: KeyboardLayout(keys: [LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1)], labels: [], choices: []),
  keymap: [
    [
      [0x04],
    ],
  ],
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(WidgetTester tester, FakeDaemon fake) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => fake)],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

int _reads(FakeDaemon fake) => fake.calls.where((c) => c.$1 == IpcMethods.keymapGet).length;

void main() {
  testWidgets('メニューで入ると読み取り専用で残り、［解除］で読み直す', (tester) async {
    final fake = FakeDaemon(_connected, keymap: _keymap);
    await _pump(tester, fake);
    expect(find.byKey(const ValueKey('vial-mode-exit')), findsNothing);
    final reads = _reads(fake);

    await chooseMenu(tester, 'menu-file', 'menu-vial-mode');
    await _settle(tester);
    expect(fake.calls.last.$1, IpcMethods.vialModeSet);
    expect(fake.calls.last.$2, {'active': true});
    expect(find.byKey(const ValueKey('vial-mode-exit')), findsOneWidget);
    // 最後に読んだ配列図と名前は残る
    expect(find.byType(KeyboardView), findsOneWidget);
    expect(find.text('Test Board'), findsWidgets);
    expect(find.textContaining('読み取り専用'), findsOneWidget);
    expect(find.text('Vial キーボードが見つかりません'), findsNothing);
    await openMenu(tester, 'menu-file');
    expect(menuEnabled(tester, 'menu-reload'), isFalse);
    expect(menuEnabled(tester, 'menu-vial-mode'), isTrue);
    await closeMenu(tester, 'menu-file');

    await tester.tap(find.byKey(const ValueKey('vial-mode-exit')));
    await _settle(tester);
    expect(fake.calls.where((c) => c.$1 == IpcMethods.vialModeSet).last.$2, {'active': false});
    expect(find.byKey(const ValueKey('vial-mode-exit')), findsNothing);
    expect(find.textContaining('読み取り専用'), findsNothing);
    expect(_reads(fake), greaterThan(reads));
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('読む前から Vialモードなら、エラーではなく Vialモードの案内を出す', (tester) async {
    final fake = FakeDaemon(
      const KeyboardStatus(state: KeyboardState.closedByVialMode, wireStatus: 'closed_by_vial_mode'),
    );
    await _pump(tester, fake);
    expect(find.text('Vialモード中です'), findsOneWidget);
    expect(find.byKey(const ValueKey('vial-mode-exit')), findsOneWidget);
    expect(find.text('キーボードと通信できません'), findsNothing);
    await _unmount(tester);
  });
}
