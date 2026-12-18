import 'package:atelier_studio/app/studio_app.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  // テーマはシステムの明暗に従う（StudioApp の themeMode: ThemeMode.system）
  runApp(const ProviderScope(child: StudioApp()));

  doWhenWindowReady(() {
    const minSize = Size(880, 640);
    appWindow.minSize = minSize;
    appWindow.size = const Size(1120, 760);
    appWindow.alignment = Alignment.center;
    appWindow.title = 'Atelier Studio';
    appWindow.show();
  });
}
