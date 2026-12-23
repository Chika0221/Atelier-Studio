// タイトルバーのメニューをテストから操作する。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _settleMenu(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// メニュー [menu]（`menu-file` など）を開く。
Future<void> openMenu(WidgetTester tester, String menu) async {
  await tester.tap(find.byKey(ValueKey(menu)));
  await _settleMenu(tester);
}

/// メニュー [menu] の項目 [item] を選ぶ。
Future<void> chooseMenu(WidgetTester tester, String menu, String item) async {
  await openMenu(tester, menu);
  await tester.tap(find.byKey(ValueKey(item)));
  await _settleMenu(tester);
}

/// 開いているメニューの項目が押せるか。
bool menuEnabled(WidgetTester tester, String item) =>
    tester.widget<MenuItemButton>(find.byKey(ValueKey(item))).onPressed != null;

/// 開いているメニューを閉じる。
Future<void> closeMenu(WidgetTester tester, String menu) async {
  await tester.tap(find.byKey(ValueKey(menu)));
  await _settleMenu(tester);
}
