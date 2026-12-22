// トースト（SnackBar）が右寄せ・最大幅 400 で、右下のボタンに重ならず、周りの操作を邪魔しないことを確かめる。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../features/app_test.dart' show FakeDaemon;
import '../features/macros/macros_page_test.dart' show FakeMacroDaemon, Stored;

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
  cols: 2,
  keycodeVersion: 6,
  layout: KeyboardLayout(
    keys: [
      LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
      LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
    ],
    labels: [],
    choices: [],
  ),
  keymap: [
    [
      [0x04, 0x05],
    ],
  ],
);

Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _pump(WidgetTester tester, Size size, DaemonApi fake) async {
  tester.view.physicalSize = size;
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

void _show(WidgetTester tester, SnackBar bar) {
  ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
      .showSnackBar(bar);
}

/// 見えているトースト本体（SnackBar 自体の矩形は余白を含むので、中の Material を測る）。
Rect _toastRect(WidgetTester tester) => tester.getRect(
  find
      .descendant(of: find.byType(SnackBar), matching: find.byType(Material))
      .first,
);

void _expectRightAligned(WidgetTester tester, Size size) {
  final r = _toastRect(tester);
  expect(r.width, lessThanOrEqualTo(400.01));
  expect(
    r.right,
    inInclusiveRange(
      size.width - toastRightMargin - 8,
      size.width - toastRightMargin,
    ),
  );
  expect(r.left, greaterThan(size.width / 2));
  expect(r.bottom, lessThanOrEqualTo(size.height - toastBottomMargin));
}

void main() {
  test('toastInsetPadding は幅が狭くても左 16 を下回らない', () {
    expect(toastInsetPadding(1120).left, 1120 - 400 - 24);
    expect(toastInsetPadding(300).left, 16);
    expect(toastInsetPadding(880).right, 24);
  });

  for (final size in const [Size(1120, 760), Size(880, 640)]) {
    testWidgets(
      'マクロ画面 ${size.width.toInt()}x${size.height.toInt()}: 右寄せで［保存］に重ならず、左と下は押せる',
      (tester) async {
        final fake = FakeMacroDaemon();
        await _pump(tester, size, fake);
        await tester.tap(find.text('マクロ').first);
        await _settle(tester);
        await tester.tap(find.widgetWithText(FilledButton, '追加'));
        await _settle(tester);

        final save = find.widgetWithText(FilledButton, '保存');
        final run = find.widgetWithText(OutlinedButton, 'テスト実行');
        final saveRect = tester.getRect(save);
        final testRect = tester.getRect(run);

        _show(
          tester,
          SnackBar(
            content: Text('長い文章のトースト。' * 12),
            action: SnackBarAction(label: '元に戻す', onPressed: () {}),
            duration: const Duration(minutes: 5),
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);
        _expectRightAligned(tester, size);
        final toast = _toastRect(tester);
        expect(toast.overlaps(saveRect), isFalse);
        expect(toast.overlaps(testRect), isFalse);

        // トースト表示中も、その左・下の余白や［保存］を押せる（余白は deferToChild で素通し）
        await tester.tapAt(Offset(toast.left - 20, toast.center.dy));
        await tester.tapAt(Offset(toast.center.dx, size.height - 10));
        await tester.tap(save);
        await _settle(tester);
        // 新規の保存はダイアログなしで plan → apply される
        expect(find.text('詳細を見る'), findsNothing);
        expect(fake.macros, hasLength(1));
        // 保存後は既存マクロの編集画面になる。最小ウィンドウでもボタン行は溢れない
        expect(tester.takeException(), isNull);
        await _unmount(tester);
      },
    );

    testWidgets(
      '保存済みマクロ ${size.width.toInt()}x${size.height.toInt()}: 下部のボタンが溢れず全部そろい、右寄せのトーストが重ならない',
      (tester) async {
        final fake = FakeMacroDaemon()
          ..macros['copy'] = Stored(
            const MacroDef(
              id: 'copy',
              name: 'コピー',
              actions: [
                MacroAction(MacroAction.sendKeys, {
                  'keys': ['LCTL', 'C'],
                }),
              ],
            ),
            'rev-a',
          );
        await _pump(tester, size, fake);
        await tester.tap(find.text('マクロ').first);
        await _settle(tester);
        await tester.tap(find.text('コピー'));
        await _settle(tester);
        expect(tester.takeException(), isNull);

        // 全部の操作が残っている（狭いときの複製・削除は Tooltip 付きのアイコン、広いときは文字つき）
        final wide = size.width >= 1000;
        expect(find.text('複製'), wide ? findsOneWidget : findsNothing);
        expect(find.text('削除'), wide ? findsOneWidget : findsNothing);
        expect(find.byTooltip('複製'), wide ? findsNothing : findsOneWidget);
        expect(find.byTooltip('削除'), wide ? findsNothing : findsOneWidget);
        final run = find.widgetWithText(OutlinedButton, 'テスト実行');
        final revert = find.widgetWithText(TextButton, '元に戻す');
        final save = find.widgetWithText(FilledButton, '保存');
        expect(run, findsOneWidget);
        expect(revert, findsOneWidget);
        expect(save, findsOneWidget);

        // 右端のカードの内側に収まり、重なり合わない
        final rects = [
          for (final f in [
            if (wide) find.widgetWithText(TextButton, '複製') else find.byTooltip('複製'),
            if (wide) find.widgetWithText(TextButton, '削除') else find.byTooltip('削除'),
            run,
            revert,
            save,
          ])
            tester.getRect(f),
        ];
        for (final r in rects) {
          expect(r.right, lessThanOrEqualTo(size.width - 16));
          expect(r.bottom, lessThanOrEqualTo(size.height));
        }
        for (var i = 0; i < rects.length; i++) {
          for (var j = i + 1; j < rects.length; j++) {
            expect(rects[i].overlaps(rects[j]), isFalse, reason: '$i と $j');
          }
        }
        // ［テスト実行］の文字が切れていない（ボタンが文字より狭くならない）
        expect(tester.getSize(run).width, greaterThan(100));

        _show(
          tester,
          SnackBar(
            content: Text('長い文章のトースト。' * 12),
            action: SnackBarAction(label: '元に戻す', onPressed: () {}),
            duration: const Duration(minutes: 5),
          ),
        );
        await _settle(tester);
        _expectRightAligned(tester, size);
        final toast = _toastRect(tester);
        for (final r in rects) {
          expect(toast.overlaps(r), isFalse);
        }
        expect(tester.takeException(), isNull);
        await _unmount(tester);
      },
    );

    testWidgets(
      'キーマップ画面 ${size.width.toInt()}x${size.height.toInt()}: 右寄せで［適用］に重ならず、押せる',
      (tester) async {
        final fake = FakeDaemon(
          const KeyboardStatus(
            state: KeyboardState.connected,
            wireStatus: 'connected',
            keyboard: _kb,
          ),
          keymap: _keymap,
        );
        await _pump(tester, size, fake);

        final apply = find.text('適用');
        final applyRect = tester.getRect(apply);
        _show(
          tester,
          const SnackBar(
            content: Text('キーボードに書き込みました'),
            duration: Duration(minutes: 5),
          ),
        );
        await _settle(tester);
        _expectRightAligned(tester, size);
        expect(_toastRect(tester).overlaps(applyRect), isFalse);

        // 左側の背景の押下はトーストに奪われない（ボタンまで届く）
        final hit = tester.hitTestOnBinding(applyRect.center);
        expect(
          hit.path.any(
            (e) => e.target.runtimeType.toString().contains('SnackBar'),
          ),
          isFalse,
        );
        await _unmount(tester);
      },
    );
  }

  testWidgets('アクション付きのトーストで［元に戻す］を押せ、押すと閉じる', (tester) async {
    var undone = 0;
    final fake = FakeMacroDaemon();
    await _pump(tester, const Size(880, 640), fake);
    _show(
      tester,
      SnackBar(
        content: const Text('AI がキーを変更しました'),
        action: SnackBarAction(label: '元に戻す', onPressed: () => undone++),
        duration: const Duration(minutes: 5),
      ),
    );
    await _settle(tester);
    _expectRightAligned(tester, const Size(880, 640));
    await tester.tap(find.text('元に戻す').last);
    await _settle(tester);
    expect(undone, 1);
    await _unmount(tester);
  });
}
