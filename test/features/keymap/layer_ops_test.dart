// レイヤーの操作とファイル入出力の画面: メニュー・タブの上のボタン・［元に戻す］・Vialモード。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/data/keymap_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/menu.dart';
import '../app_test.dart' show FakeDaemon;

class FakeKeymapFiles implements KeymapFiles {
  PickedKeymap? picked;
  String? saved;

  @override
  Future<PickedKeymap?> pickKeymap() async => picked;

  @override
  Future<String?> saveKeymap({required String suggestedName, required String text}) async {
    saved = text;
    return suggestedName;
  }
}

const _keymap = KeymapData(
  layers: 2,
  rows: 1,
  cols: 2,
  keycodeVersion: 6,
  layout: KeyboardLayout(
    keys: [LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1), LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1)],
    labels: [],
    choices: [],
  ),
  keymap: [
    [
      [0x04, 0x05],
    ],
    [
      [0x06, 0x07],
    ],
  ],
);

Future<void> _settle(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<(FakeDaemon, FakeKeymapFiles)> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fake = FakeDaemon(
    const KeyboardStatus(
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
    ),
    keymap: _keymap,
  );
  final files = FakeKeymapFiles();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        daemonConnectorProvider.overrideWithValue(() async => fake),
        keymapFilesProvider.overrideWithValue(files),
      ],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester, 10);
  return (fake, files);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

/// 表示中のレイヤーの (0, col) が [name] か（未適用のキーは「KC_A（未適用）」）。
Finder _key(int col, String name) => find.byTooltip('(0, $col)  $name');

bool _writes(FakeDaemon fake) =>
    fake.calls.any((c) => c.$1 == IpcMethods.keymapApply || c.$1 == IpcMethods.keymapSetKey);

void main() {
  testWidgets('タブの上のボタンからコピーし、［元に戻す］1回で全部戻る。キーボードには書かない', (tester) async {
    final (fake, _) = await _pump(tester);
    await _tap(tester, find.byKey(const ValueKey('keymap-layer-menu')));
    await _tap(tester, find.text('このレイヤーを別のレイヤーにコピー…'));
    expect(find.textContaining('レイヤー番号は書き換えません'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('layer-target-1')));
    expect(find.text('レイヤー 0 をレイヤー 1 にコピーしました（2 キー）'), findsOneWidget);

    await _tap(tester, find.byKey(const ValueKey('keymap-layer-1')));
    expect(_key(0, 'KC_A（未適用）'), findsOneWidget);
    await _tap(tester, find.text('元に戻す'));
    expect(_key(0, 'KC_C'), findsOneWidget);
    expect(_key(1, 'KC_D'), findsOneWidget);
    expect(_writes(fake), isFalse);
    await _unmount(tester);
  });

  testWidgets('メニューから入れ替える', (tester) async {
    final (fake, _) = await _pump(tester);
    await chooseMenu(tester, 'menu-edit', 'menu-layer-swap');
    await _tap(tester, find.byKey(const ValueKey('layer-target-1')));
    expect(_key(0, 'KC_C（未適用）'), findsOneWidget);
    await chooseMenu(tester, 'menu-edit', 'menu-undo');
    expect(_key(0, 'KC_A'), findsOneWidget);
    expect(_key(1, 'KC_B'), findsOneWidget);
    expect(_writes(fake), isFalse);
    await _unmount(tester);
  });

  testWidgets('読み込みは下書きに1操作で載り、書き出しは下書きを含まないことを伝える', (tester) async {
    final (fake, files) = await _pump(tester);
    files.picked = const PickedKeymap(
      name: 'km.yaml',
      text: 'layers:\n  - index: 0\n    keys:\n      R0C0: KC_Z\n      R0C1: KC_Y\n',
    );
    await chooseMenu(tester, 'menu-file', 'menu-keymap-import');
    expect(find.text('km.yaml を下書きに読み込みました（2 キー）'), findsOneWidget);
    expect(_key(0, 'KC_Z（未適用）'), findsOneWidget);

    await chooseMenu(tester, 'menu-file', 'menu-keymap-export');
    expect(files.saved, contains('R0C0: KC_A'));
    expect(files.saved, isNot(contains('KC_Z')));
    expect(find.textContaining('未適用の 2 キーは含まれていません'), findsOneWidget);

    await chooseMenu(tester, 'menu-edit', 'menu-undo');
    expect(_key(0, 'KC_A'), findsOneWidget);
    expect(_key(1, 'KC_B'), findsOneWidget);
    expect(_writes(fake), isFalse);
    await _unmount(tester);
  });

  testWidgets('おかしいファイルは何も載せずに理由を出す', (tester) async {
    final (_, files) = await _pump(tester);
    files.picked = const PickedKeymap(
      name: 'km.yaml',
      text: 'layers:\n  - index: 0\n    keys:\n      R0C0: KC_Z\n      R0C1: KC_NOPE\n',
    );
    await chooseMenu(tester, 'menu-file', 'menu-keymap-import');
    expect(find.text('キーマップを読み込めません'), findsOneWidget);
    expect(find.textContaining('レイヤー 0 R0C1'), findsOneWidget);
    await _tap(tester, find.text('閉じる'));
    expect(_key(0, 'KC_A'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('Vialモード中は、レイヤーの操作とファイルの読み書きができない', (tester) async {
    await _pump(tester);
    await chooseMenu(tester, 'menu-file', 'menu-vial-mode');
    await openMenu(tester, 'menu-file');
    expect(menuEnabled(tester, 'menu-keymap-import'), isFalse);
    expect(menuEnabled(tester, 'menu-keymap-export'), isFalse);
    await closeMenu(tester, 'menu-file');
    await openMenu(tester, 'menu-edit');
    expect(menuEnabled(tester, 'menu-layer-copy'), isFalse);
    expect(menuEnabled(tester, 'menu-layer-swap'), isFalse);
    await closeMenu(tester, 'menu-edit');
    final button = tester.widget<PopupMenuButton<Object?>>(
      find.descendant(
        of: find.byKey(const ValueKey('keymap-layer-menu')),
        matching: find.byWidgetPredicate((w) => w is PopupMenuButton),
        matchRoot: true,
      ),
    );
    expect(button.enabled, isFalse);
    await _unmount(tester);
  });
}
