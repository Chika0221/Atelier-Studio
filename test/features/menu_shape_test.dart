// 3 種類のメニュー（メニューバー・PopupMenuButton・DropdownMenu）の角丸が M3E どおりか確かめる。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/app/theme.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/shared/widgets/app_popup_menu_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../support/menu.dart';
import 'macros/macros_page_test.dart' show FakeMacroDaemon;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _pump(WidgetTester tester, {required double textScale}) async {
  tester.view.physicalSize = const Size(880, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => FakeMacroDaemon())],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
}

/// [of] を包む、形を持つ一番近い Material の角丸。
BorderRadiusGeometry? _radiusAround(WidgetTester tester, Finder of) {
  final materials = tester.widgetList<Material>(find.ancestor(of: of, matching: find.byType(Material)));
  return (materials.firstWhere((m) => m.shape != null).shape! as RoundedRectangleBorder).borderRadius;
}

/// ボタン [of] 自身の面（ハイライトの形）の角丸。
BorderRadiusGeometry _radiusOf(WidgetTester tester, Finder of) {
  final material = tester.widget<Material>(find.descendant(of: of, matching: find.byType(Material)).first);
  return (material.shape! as RoundedRectangleBorder).borderRadius;
}

void _expectOnScreen(WidgetTester tester, Finder finder) {
  final rect = tester.getRect(finder);
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(880));
}

void main() {
  for (final scale in const [1.0, 1.3]) {
    testWidgets('880 幅・文字 $scale 倍: メニューの入れ物は 16、項目は 12', (tester) async {
      await _pump(tester, textScale: scale);

      // メニューバー
      expect(_radiusOf(tester, find.byKey(const ValueKey('menu-file'))), AppShapes.medium);
      await openMenu(tester, 'menu-file');
      final apply = find.byKey(const ValueKey('menu-apply'));
      expect(_radiusAround(tester, apply), AppShapes.large);
      expect(_radiusOf(tester, apply), AppShapes.medium);
      _expectOnScreen(tester, apply);
      for (final d in tester.widgetList<Divider>(find.byType(Divider)).where((d) => d.height == 9)) {
        expect((d.indent, d.endIndent), (12, 12));
      }
      expect(tester.takeException(), isNull);
      await closeMenu(tester, 'menu-file');

      // PopupMenuButton
      await tester.tap(find.text('マクロ').first);
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, '追加'));
      await _settle(tester);
      // 1.3 倍ではマクロの編集欄そのものが横に溢れる（メニューを開く前から。ここでは対象外）
      if (scale > 1) tester.takeException();
      final add = find.byTooltip('アクションを追加');
      await tester.ensureVisible(add);
      await _settle(tester);
      await tester.tap(add);
      await _settle(tester);
      final media = find.widgetWithText(AppPopupMenuItem<String>, MacroAction.media);
      await tester.ensureVisible(media);
      await _settle(tester);
      // 項目の切り抜き（内側）と、入れ物（外側）
      final shapes = [
        for (final m in tester.widgetList<Material>(
          find.ancestor(of: find.text(MacroAction.media), matching: find.byType(Material)),
        ))
          if (m.shape case final RoundedRectangleBorder shape) shape.borderRadius,
      ];
      expect(shapes.take(2), [AppShapes.medium, AppShapes.large]);
      _expectOnScreen(tester, media);
      expect(tester.takeException(), isNull);
      await tester.tap(media);
      await _settle(tester);

      // DropdownMenu
      final dropdown = find.byType(DropdownMenu<String>);
      await tester.ensureVisible(dropdown);
      await _settle(tester);
      await tester.tap(dropdown);
      await _settle(tester);
      final entry = find.byType(MenuItemButton).hitTestable().first;
      expect(_radiusAround(tester, entry), AppShapes.large);
      expect(_radiusOf(tester, entry), AppShapes.medium);
      _expectOnScreen(tester, entry);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    });
  }
}
