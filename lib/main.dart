import 'package:atelier_studio/home_page/home_page.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:detent_ui/detent_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  final scope = ProviderScope(child: StudioApp());
  runApp(scope);

  doWhenWindowReady(() {
    const initialSize = Size(720, 500);
    appWindow.minSize = initialSize;
    appWindow.size = initialSize;
    appWindow.alignment = Alignment.center;

    appWindow.show();
  });
}

class StudioApp extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return DetentApp(home: HomePage(), themeMode: .light);
  }
}
