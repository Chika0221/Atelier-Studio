import 'package:material_ui/material_ui.dart';

/// Material 3 Expressive（M3E）のテーマ。
///
/// Flutter 3.47 以降、Material の部品は SDK の `package:flutter/material.dart` から公式パッケージ
/// `material_ui`（flutter/packages）へ移った。M3E 対応はこのパッケージ側で進んでいるので、それを使う:
///
/// - 色: `ColorScheme.fromSeed(dynamicSchemeVariant: expressive)`
/// - 文字: `Typography.material2025`（M3E の typography。`titleLargeEmphasized` などの強調スタイル付き）
/// - ボタン: Filled / Outlined / Text / Icon ボタンを `StyleVariant.material3Expressive` にする
///   （M3E の形・押したときの形の変化など。パッケージ側で「開発中」と明記されている点に注意）
/// - 読み込み表示: `LoadingIndicator`（M3E の形が変わるインジケータ）
/// - 形: `MaterialShapes` / `MaterialShapeBorder`（cookie・clover などの M3E の形）と、
///   M3E の角丸スケール [AppShapes]
/// - 動き: `Springs`（M3E の spring トークン）。`app/motion.dart` で Curve にして使う
ThemeData buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF5B4BE8),
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.expressive,
  );
  const expressive = StyleVariant.material3Expressive;

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    // 日本語が多いので丸ゴシックを全スタイル（強調スタイルを含む）に当てる
    fontFamily: 'Kosugi Maru',
    typography: Typography.material2025(colorScheme: scheme, platform: TargetPlatform.linux),
    scaffoldBackgroundColor: scheme.surfaceContainer,
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLowest,
      margin: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: AppShapes.extraLargeIncreased),
      clipBehavior: Clip.antiAlias,
    ),
    filledButtonTheme: const FilledButtonThemeData(variant: expressive),
    outlinedButtonTheme: const OutlinedButtonThemeData(variant: expressive),
    textButtonTheme: const TextButtonThemeData(variant: expressive),
    iconButtonTheme: const IconButtonThemeData(variant: expressive),
    elevatedButtonTheme: const ElevatedButtonThemeData(variant: expressive),
    chipTheme: ChipThemeData(
      shape: const RoundedRectangleBorder(borderRadius: AppShapes.medium),
      side: BorderSide.none,
      backgroundColor: scheme.surfaceContainerHigh,
      selectedColor: scheme.secondaryContainer,
      showCheckmark: false,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: Colors.transparent,
      indicatorColor: scheme.primaryContainer,
      indicatorShape: const StadiumBorder(),
      labelType: NavigationRailLabelType.all,
      selectedIconTheme: IconThemeData(color: scheme.onPrimaryContainer),
    ),
    dialogTheme: const DialogThemeData(shape: RoundedRectangleBorder(borderRadius: AppShapes.extraLargeIncreased)),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: AppShapes.large),
    ),
    searchBarTheme: SearchBarThemeData(
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
      shape: const WidgetStatePropertyAll(StadiumBorder()),
    ),
  );
}

/// M3E の shape スケール（角丸の半径）。
abstract final class AppShapes {
  static const small = BorderRadius.all(Radius.circular(8));
  static const medium = BorderRadius.all(Radius.circular(12));
  static const large = BorderRadius.all(Radius.circular(16));
  static const largeIncreased = BorderRadius.all(Radius.circular(20));
  static const extraLarge = BorderRadius.all(Radius.circular(28));
  static const extraLargeIncreased = BorderRadius.all(Radius.circular(32));
  static const extraExtraLarge = BorderRadius.all(Radius.circular(48));
}
