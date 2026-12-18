import 'package:material_ui/material_ui.dart';

import 'shell.dart';
import 'theme.dart';

/// アプリ本体。テーマはシステムの明暗に従う（`ThemeMode.system`）。
class StudioApp extends StatelessWidget {
  const StudioApp({super.key, this.showTitleBar = true});

  final bool showTitleBar;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Atelier Studio',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: Shell(showTitleBar: showTitleBar),
    );
  }
}
