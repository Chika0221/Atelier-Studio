import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'shell.dart';
import 'theme.dart';

/// トーストの最大幅。
const double toastMaxWidth = 400;

/// トーストの右端と下端の余白。下は右下の［保存］［適用］などのボタンに重ならない高さにする。
const double toastRightMargin = 24;
const double toastBottomMargin = 88;
const double _toastMinLeft = 16;

/// 画面幅 [screenWidth] で、トーストを右寄せ・最大幅 [toastMaxWidth] にする `SnackBar` の余白。
///
/// `SnackBarThemeData.width` は中央寄せになるので、左の余白で幅を絞る。
EdgeInsets toastInsetPadding(double screenWidth) {
  final left = math.max(
    _toastMinLeft,
    screenWidth - toastMaxWidth - toastRightMargin,
  );
  return EdgeInsets.fromLTRB(left, 0, toastRightMargin, toastBottomMargin);
}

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
      builder: (context, child) {
        // 全 SnackBar を右寄せのトーストにする。ウィンドウ幅の変化にも追従する。
        final theme = Theme.of(context);
        final width = MediaQuery.sizeOf(context).width;
        return Theme(
          data: theme.copyWith(
            snackBarTheme: theme.snackBarTheme.copyWith(
              insetPadding: toastInsetPadding(width),
            ),
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: Shell(showTitleBar: showTitleBar),
    );
  }
}
