// タイトルバーのメニューバー（ファイル・編集・表示・AI）と、中央の「キーボード名 ● 未適用 n」を確かめる。
import 'package:atelier_studio/app/app_icons.dart';
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/chat/chat_controller.dart';
import 'package:atelier_studio/features/agent/chat/claude_launch.dart';
import 'package:atelier_studio/shared/widgets/window_title_bar.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../support/menu.dart';
import 'app_test.dart' show FakeDaemon;

const _kb = KeyboardInfo(
  name: 'Test Board',
  vendorId: 0xFEED,
  productId: 1,
  path: '/dev/hidraw7',
  viaProtocol: 9,
  vialProtocol: 6,
  keyboardUid: '1122334455667788',
);

const _keymap = KeymapData(
  layers: 1,
  rows: 1,
  cols: 3,
  keycodeVersion: 6,
  layout: KeyboardLayout(
    keys: [
      LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
      LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
      LayoutKey(row: 0, col: 2, x: 2, y: 0, w: 1, h: 1),
    ],
    labels: [],
    choices: [],
  ),
  keymap: [
    [
      [0x04, 0x05, 0x06],
    ],
  ],
);

const _pending = Pending(
  id: 'ap-1',
  at: '2026-12-19T12:00:00Z',
  expiresAt: '2026-12-19T12:02:00Z',
  expiresInSecs: 120,
  source: HistorySource.agent,
  method: 'keymap.apply',
  command: 'atelier keymap apply km.yaml',
  summary: '1 キー（L0）',
  keyboardUid: '1122334455667788',
  changedCount: 1,
  changes: [KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07)],
  findings: [],
);

Future<void> _settle(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<FakeDaemon> _pump(WidgetTester tester, {KeyboardInfo kb = _kb, Size size = const Size(1280, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fake = FakeDaemon(
    KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: kb),
    keymap: _keymap,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        daemonConnectorProvider.overrideWithValue(() async => fake),
        claudePrepareProvider.overrideWithValue(
          ({String? resume}) async =>
              const ClaudeLaunch(executable: 'claude', arguments: [], environment: {}, workingDirectory: '/tmp'),
        ),
      ],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester, 10);
  return fake;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

/// キー `(0, col)` に [code] を置いて下書きにする。
Future<void> _edit(WidgetTester tester, String key, String code) async {
  await tester.tap(find.byTooltip(key));
  await _settle(tester);
  await tester.tap(find.byTooltip(code));
  await _settle(tester);
}

Future<void> _editTwo(WidgetTester tester) async {
  await _edit(tester, '(0, 0)  KC_A', 'KC_C\n0x0006');
  await _edit(tester, '(0, 1)  KC_B', 'KC_D\n0x0007');
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _settle(tester);
}

int _count(FakeDaemon fake, String method) => fake.calls.where((c) => c.$1 == method).length;

/// メニューを開いて、項目の有効・無効を確かめてから閉じる。
Future<void> _expectEnabled(WidgetTester tester, String menu, Map<String, bool> items) async {
  await openMenu(tester, menu);
  expect({for (final k in items.keys) k: menuEnabled(tester, k)}, items);
  await closeMenu(tester, menu);
}

Finder get _title => find.byKey(const ValueKey('window-title'));
Finder _inTitle(String text) => find.descendant(of: _title, matching: find.textContaining(text, findRichText: true));

bool _checked(WidgetTester tester, String item) =>
    find.descendant(of: find.byKey(ValueKey(item)), matching: find.byIcon(AppIcons.check)).evaluate().isNotEmpty;

void main() {
  testWidgets('下書きの有無で、ファイルと編集の有効・無効が変わる', (tester) async {
    await _pump(tester);
    await _expectEnabled(tester, 'menu-file', {
      'menu-apply': false,
      'menu-discard': false,
      'menu-reload': true,
      'bundle-import': false,
      'bundle-export-macro': false,
      'bundle-export-action': false,
      'menu-exit': true,
    });
    await _expectEnabled(tester, 'menu-edit', {'menu-undo': false, 'menu-redo': false});

    await _editTwo(tester);
    await _expectEnabled(tester, 'menu-file', {'menu-apply': true, 'menu-discard': true});
    await _expectEnabled(tester, 'menu-edit', {'menu-undo': true, 'menu-redo': false});
    await _unmount(tester);
  });

  testWidgets('元に戻す・やり直す・破棄・適用をメニューから行える', (tester) async {
    final fake = await _pump(tester);
    await _editTwo(tester);
    expect(_inTitle('未適用 2'), findsOneWidget);

    await chooseMenu(tester, 'menu-edit', 'menu-undo');
    expect(_inTitle('未適用 1'), findsOneWidget);
    await chooseMenu(tester, 'menu-edit', 'menu-redo');
    expect(_inTitle('未適用 2'), findsOneWidget);

    await chooseMenu(tester, 'menu-file', 'menu-discard');
    expect(_inTitle('未適用'), findsNothing);
    expect(find.text('2 キーの下書きを破棄しました'), findsOneWidget);

    await _edit(tester, '(0, 0)  KC_A', 'KC_C\n0x0006');
    await chooseMenu(tester, 'menu-file', 'menu-apply');
    expect(_count(fake, IpcMethods.keymapApply) + _count(fake, IpcMethods.keymapSetKey), 1);
    expect(_inTitle('未適用'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('Ctrl+Z はメニューを使ったあとも 1 回だけ効き、検索欄の中では下書きに触れない', (tester) async {
    await _pump(tester);
    await _editTwo(tester);

    await openMenu(tester, 'menu-edit');
    await closeMenu(tester, 'menu-edit');
    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(_inTitle('未適用 1'), findsOneWidget);

    await chooseMenu(tester, 'menu-edit', 'menu-redo');
    expect(_inTitle('未適用 2'), findsOneWidget);
    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(_inTitle('未適用 1'), findsOneWidget);

    await tester.enterText(find.byType(SearchBar), 'esc');
    await _settle(tester);
    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(_inTitle('未適用 1'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('読み直すは開いている画面に効き、診断・監査ログでは無効。前の画面の操作は残らない', (tester) async {
    final fake = await _pump(tester);
    final keymapReads = _count(fake, IpcMethods.keymapGet);
    await chooseMenu(tester, 'menu-file', 'menu-reload');
    expect(_count(fake, IpcMethods.keymapGet), keymapReads + 1);
    await _editTwo(tester);

    await chooseMenu(tester, 'menu-view', 'menu-page-1');
    final macroReads = _count(fake, IpcMethods.macroList);
    await chooseMenu(tester, 'menu-file', 'menu-reload');
    expect(_count(fake, IpcMethods.macroList), macroReads + 1);
    expect(_count(fake, IpcMethods.keymapGet), keymapReads + 1);
    await _expectEnabled(tester, 'menu-file', {'menu-apply': false, 'menu-discard': false, 'bundle-import': true});
    await _expectEnabled(tester, 'menu-edit', {'menu-undo': false, 'menu-redo': false});
    await _expectEnabled(tester, 'menu-view', {'menu-history': false});

    for (final page in ['menu-page-2', 'menu-page-3', 'menu-page-4']) {
      await chooseMenu(tester, 'menu-view', page);
      await _expectEnabled(tester, 'menu-file', {
        'menu-apply': false,
        'menu-reload': false,
        'bundle-import': false,
        'bundle-export-macro': false,
      });
    }

    await chooseMenu(tester, 'menu-view', 'menu-page-0');
    await _expectEnabled(tester, 'menu-file', {'menu-apply': true, 'bundle-import': false, 'menu-reload': true});
    await _unmount(tester);
  });

  testWidgets('表示: 今の画面と履歴パネルに印が付く。画面を移ると履歴は閉じ、チャット中は無効', (tester) async {
    await _pump(tester);
    final panel = find.byKey(const ValueKey('keymap-right'));
    await openMenu(tester, 'menu-view');
    expect([for (var i = 0; i < 5; i++) _checked(tester, 'menu-page-$i')], [true, false, false, false, false]);
    expect(_checked(tester, 'menu-history'), isFalse);
    await closeMenu(tester, 'menu-view');

    await chooseMenu(tester, 'menu-view', 'menu-history');
    expect(panel, findsOneWidget);
    await openMenu(tester, 'menu-view');
    expect(_checked(tester, 'menu-history'), isTrue);
    await closeMenu(tester, 'menu-view');
    await chooseMenu(tester, 'menu-view', 'menu-history');
    expect(panel, findsNothing);

    await chooseMenu(tester, 'menu-view', 'menu-history');
    await chooseMenu(tester, 'menu-view', 'menu-page-2');
    await openMenu(tester, 'menu-view');
    expect([for (var i = 0; i < 5; i++) _checked(tester, 'menu-page-$i')], [false, false, true, false, false]);
    await closeMenu(tester, 'menu-view');
    await chooseMenu(tester, 'menu-view', 'menu-page-0');
    expect(panel, findsNothing);

    await chooseMenu(tester, 'menu-ai', 'menu-chat');
    await _expectEnabled(tester, 'menu-view', {'menu-history': false});
    await _unmount(tester);
  });

  testWidgets('AI: チャットの開閉・新しい会話・承認待ち', (tester) async {
    final fake = await _pump(tester);
    await openMenu(tester, 'menu-ai');
    expect(find.text('チャットを開く'), findsOneWidget);
    expect(find.text('承認待ちを確かめる（0 件）'), findsOneWidget);
    expect(menuEnabled(tester, 'menu-pending'), isFalse);
    await closeMenu(tester, 'menu-ai');

    await chooseMenu(tester, 'menu-ai', 'menu-new-chat');
    expect(find.byTooltip('新しい会話'), findsOneWidget, reason: 'パネルが開く');
    await openMenu(tester, 'menu-ai');
    expect(find.text('チャットを閉じる'), findsOneWidget);
    await closeMenu(tester, 'menu-ai');
    await chooseMenu(tester, 'menu-ai', 'menu-chat');
    expect(find.byTooltip('新しい会話'), findsNothing);

    fake.emit(const ApprovalCreatedEvent(_pending));
    await _settle(tester);
    await openMenu(tester, 'menu-ai');
    expect(find.text('承認待ちを確かめる（1 件）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-pending')));
    await _settle(tester);
    expect(find.text('AI の変更を承認しますか？'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('終了は未適用の変更を確かめる', (tester) async {
    await _pump(tester);
    await _editTwo(tester);
    await chooseMenu(tester, 'menu-file', 'menu-exit');
    expect(find.text('未適用の変更があります'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    expect(_inTitle('未適用 2'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('中央の表示: 下書きの件数を全画面で出し、未接続でも残った件数は出す', (tester) async {
    final semantics = tester.ensureSemantics();
    final fake = await _pump(tester);
    expect(_inTitle('Test Board'), findsOneWidget);
    expect(_inTitle('未適用'), findsNothing);
    expect(find.text('接続済み'), findsOneWidget);

    await _edit(tester, '(0, 0)  KC_A', 'KC_C\n0x0006');
    expect(_inTitle('未適用 1'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('未適用の変更 1 件')), findsOneWidget);
    await _edit(tester, '(0, 1)  KC_B', 'KC_D\n0x0007');
    expect(_inTitle('未適用 2'), findsOneWidget);
    // ウィンドウの中央
    expect(tester.getCenter(_title).dx, closeTo(640, 1));

    for (final page in ['menu-page-1', 'menu-page-2', 'menu-page-3', 'menu-page-4']) {
      await chooseMenu(tester, 'menu-view', page);
      expect(_inTitle('Test Board'), findsOneWidget);
      expect(_inTitle('未適用 2'), findsOneWidget);
    }

    fake.emit(const KeyboardChanged(KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found')));
    await _settle(tester);
    expect(_inTitle('Test Board'), findsNothing);
    expect(_inTitle('未適用 2'), findsOneWidget);
    expect(find.text('キーボード未接続'), findsOneWidget);
    await chooseMenu(tester, 'menu-view', 'menu-page-0');
    await _expectEnabled(tester, 'menu-file', {'menu-apply': false, 'menu-discard': false, 'menu-reload': false});
    semantics.dispose();
    await _unmount(tester);
  });

  testWidgets('下書きが無いまま未接続なら、中央には何も出さない', (tester) async {
    final fake = await _pump(tester);
    fake.emit(const KeyboardChanged(KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found')));
    await _settle(tester);
    expect(find.descendant(of: _title, matching: find.byType(Text)), findsNothing);
    await _unmount(tester);
  });

  for (final scale in const [1.0, 1.3]) {
    testWidgets('880 幅・文字 $scale 倍: 長いキーボード名と承認待ちがあっても溢れず、件数が残る', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const long = KeyboardInfo(
        name: 'とてもとても長い名前の分割キーボード Extra Long Edition Rev.2',
        vendorId: 0xFEED,
        productId: 1,
        path: '/dev/hidraw7',
        viaProtocol: 9,
        vialProtocol: 6,
        keyboardUid: '1122334455667788',
      );
      final fake = await _pump(tester, kb: long, size: const Size(880, 640));
      await _editTwo(tester);
      fake.emit(const ApprovalCreatedEvent(_pending));
      await _settle(tester);
      expect(tester.takeException(), isNull);

      final count = _inTitle('未適用 2');
      expect(count, findsOneWidget);
      final menuRight = tester.getRect(find.byKey(const ValueKey('menu-ai'))).right;
      final chipLeft = tester.getRect(find.text('承認待ち 1')).left;
      final rect = tester.getRect(count);
      expect(rect.left, greaterThanOrEqualTo(menuRight));
      expect(rect.right, lessThanOrEqualTo(chipLeft));
      expect(rect.width, greaterThan(0));
      // ウィンドウ全体の「AI が操作中」はメニューに重ならない
      final menuBottom = tester.getRect(find.byKey(const ValueKey('menu-file'))).bottom;
      for (final label in find.text('AI が操作中').evaluate()) {
        expect(tester.getRect(find.byWidget(label.widget)).top, greaterThan(menuBottom));
      }
      // 開いたメニューも溢れない
      for (final m in ['menu-file', 'menu-edit', 'menu-view', 'menu-ai']) {
        await openMenu(tester, m);
        expect(tester.takeException(), isNull, reason: m);
        await closeMenu(tester, m);
      }
      await _unmount(tester);
    });
  }

  testWidgets('タイトル行: MoveWindow を敷いても高さが決まり、中央の表示の上も後ろのドラッグ領域に届く', (tester) async {
    tester.view.physicalSize = const Size(880, 100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TitleRow(
                background: MoveWindow(child: const SizedBox.expand()),
                title: const Text('題名'),
                end: const SizedBox(width: 138, height: 30),
              ),
              TitleRow(
                background: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => taps++),
                title: const Text('題名2'),
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(MoveWindow)), const Size(880, titleRowHeight));
    expect(tester.getCenter(find.text('題名')).dx, closeTo(440, 1));
    await tester.tapAt(tester.getCenter(find.text('題名2')));
    expect(taps, 1);
  });
}
