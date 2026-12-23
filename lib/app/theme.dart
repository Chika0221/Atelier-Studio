import 'package:material_ui/material_ui.dart';

/// Material 3 Expressive（M3E）のテーマ。
///
/// Flutter 3.47 以降、Material の部品は SDK の `package:flutter/material.dart` から公式パッケージ
/// `material_ui`（flutter/packages）へ移った。M3E 対応はこのパッケージ側で進んでいるので、それを使う:
///
/// - 色: detent_ui のトークンに合わせた手動の配色（[_lightColors] / [_darkColors]）。黄色は明暗共通で
///   上に濃色の文字、背景は無彩色。expressive の自動配色は、黄色が明るいテーマで暗いオリーブになり、
///   ピンクや青も混ざるため使わない
/// - 文字: `Typography.material2025`（M3E の typography。`titleLargeEmphasized` などの強調スタイル付き）
/// - ボタン: Filled / Outlined / Text / Icon ボタンを `StyleVariant.material3Expressive` にする
///   （M3E の形・押したときの形の変化など。パッケージ側で「開発中」と明記されている点に注意）
/// - 読み込み表示: `LoadingIndicator`（M3E の形が変わるインジケータ）
/// - 形: `MaterialShapes` / `MaterialShapeBorder`（cookie・clover などの M3E の形）と、
///   M3E の角丸スケール [AppShapes]
/// - 動き: `Springs`（M3E の spring トークン）。`app/motion.dart` で Curve にして使う
ThemeData buildTheme(Brightness brightness) {
  final scheme = _buildColorScheme(brightness);
  const expressive = StyleVariant.material3Expressive;
  // M3E のメニュー: 入れ物は 16、内側に 4 空けて、項目のハイライトは 12（入れ物と同心）
  const menuShape = RoundedRectangleBorder(borderRadius: AppShapes.large);
  const menuPadding = EdgeInsets.all(4);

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
    // 既定の文字色は primary（黄色）で、明るい背景では読めないため onSurface にする
    outlinedButtonTheme: OutlinedButtonThemeData(
      variant: expressive,
      style: OutlinedButton.styleFrom(foregroundColor: scheme.onSurface, iconColor: scheme.onSurface),
    ),
    textButtonTheme: TextButtonThemeData(
      variant: expressive,
      style: TextButton.styleFrom(foregroundColor: scheme.onSurface, iconColor: scheme.onSurface),
    ),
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
    popupMenuTheme: const PopupMenuThemeData(shape: menuShape, menuPadding: menuPadding),
    // MenuBar の下のメニューと DropdownMenu の一覧の両方に効く
    menuTheme: const MenuThemeData(
      style: MenuStyle(shape: WidgetStatePropertyAll(menuShape), padding: WidgetStatePropertyAll(menuPadding)),
    ),
    menuButtonTheme: const MenuButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: AppShapes.medium))),
    ),
    searchBarTheme: SearchBarThemeData(
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
      shape: const WidgetStatePropertyAll(StadiumBorder()),
    ),
  );
}

/// 配色を作る。
///
/// 指定していない役割（inverseSurface・shadow・fixed 系など）も灰色で埋めるため、土台は
/// monochrome の自動配色にし、detent_ui のトークンで上書きする。surfaceTint は土台のまま。
ColorScheme _buildColorScheme(Brightness brightness) {
  final base = ColorScheme.fromSeed(
    seedColor: _yellow,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
  );
  final c = brightness == Brightness.light ? _lightColors : _darkColors;
  return base.copyWith(
    primary: c.primary,
    onPrimary: c.onPrimary,
    primaryContainer: c.primaryContainer,
    onPrimaryContainer: c.onPrimaryContainer,
    secondary: c.secondary,
    onSecondary: c.onSecondary,
    secondaryContainer: c.secondaryContainer,
    onSecondaryContainer: c.onSecondaryContainer,
    tertiary: c.tertiary,
    onTertiary: c.onTertiary,
    tertiaryContainer: c.tertiaryContainer,
    onTertiaryContainer: c.onTertiaryContainer,
    error: c.error,
    onError: c.onError,
    errorContainer: c.errorContainer,
    onErrorContainer: c.onErrorContainer,
    surface: c.surface,
    surfaceContainerLowest: c.surfaceContainerLowest,
    surfaceContainerLow: c.surfaceContainerLow,
    surfaceContainer: c.surfaceContainer,
    surfaceContainerHigh: c.surfaceContainerHigh,
    surfaceContainerHighest: c.surfaceContainerHighest,
    onSurface: c.onSurface,
    onSurfaceVariant: c.onSurfaceVariant,
    outline: c.outline,
    outlineVariant: c.outlineVariant,
  );
}

/// detent_ui の黄色。明暗どちらのテーマでも同じ値で、上には濃色の文字を載せる。
const _yellow = Color(0xFFD1D856);

/// 上書きする色の組（detent_ui のトークン）。
class _AppColors {
  const _AppColors({
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondary,
    required this.onSecondary,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.tertiary,
    required this.onTertiary,
    required this.tertiaryContainer,
    required this.onTertiaryContainer,
    required this.error,
    required this.onError,
    required this.errorContainer,
    required this.onErrorContainer,
    required this.surface,
    required this.surfaceContainerLowest,
    required this.surfaceContainerLow,
    required this.surfaceContainer,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.outline,
    required this.outlineVariant,
  });

  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondary;
  final Color onSecondary;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color tertiary;
  final Color onTertiary;
  final Color tertiaryContainer;
  final Color onTertiaryContainer;
  final Color error;
  final Color onError;
  final Color errorContainer;
  final Color onErrorContainer;
  final Color surface;
  final Color surfaceContainerLowest;
  final Color surfaceContainerLow;
  final Color surfaceContainer;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color outline;
  final Color outlineVariant;
}

/// 明るいテーマの色。
const _lightColors = _AppColors(
  primary: _yellow,
  onPrimary: Color(0xFF242625),
  primaryContainer: Color(0xFFB8BCB9),
  onPrimaryContainer: Color(0xFF242625),
  secondary: Color(0xFF5B5F5C),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFE3E6E4),
  onSecondaryContainer: Color(0xFF242625),
  tertiary: Color(0xFF4D514F),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFD5D8D6),
  onTertiaryContainer: Color(0xFF242625),
  error: Color(0xFF9C4342),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFF4DEDC),
  onErrorContainer: Color(0xFF893132),
  surface: Color(0xFFF7FAF8),
  surfaceContainerLowest: Color(0xFFFCFEFD),
  surfaceContainerLow: Color(0xFFF7FAF8),
  surfaceContainer: Color(0xFFF1F4F3),
  surfaceContainerHigh: Color(0xFFE3E6E4),
  surfaceContainerHighest: Color(0xFFD5D8D6),
  onSurface: Color(0xFF242625),
  onSurfaceVariant: Color(0xFF5B5F5C),
  outline: Color(0xFF787D7A),
  outlineVariant: Color(0xFFC6CAC8),
);

/// 暗いテーマの色。
const _darkColors = _AppColors(
  primary: _yellow,
  onPrimary: Color(0xFF242625),
  primaryContainer: Color(0xFF5B5F5C),
  onPrimaryContainer: Color(0xFFF1F4F3),
  secondary: Color(0xFFB8BCB9),
  onSecondary: Color(0xFF242625),
  secondaryContainer: Color(0xFF3F4240),
  onSecondaryContainer: Color(0xFFF1F4F3),
  tertiary: Color(0xFFC6CAC8),
  onTertiary: Color(0xFF242625),
  tertiaryContainer: Color(0xFF4D514F),
  onTertiaryContainer: Color(0xFFF1F4F3),
  error: Color(0xFFF69B96),
  onError: Color(0xFF242625),
  errorContainer: Color(0xFF5C2B2A),
  onErrorContainer: Color(0xFFFFB1AC),
  surface: Color(0xFF111312),
  surfaceContainerLowest: Color(0xFF0A0C0B),
  surfaceContainerLow: Color(0xFF111312),
  surfaceContainer: Color(0xFF181A19),
  surfaceContainerHigh: Color(0xFF242625),
  surfaceContainerHighest: Color(0xFF343635),
  onSurface: Color(0xFFF1F4F3),
  onSurfaceVariant: Color(0xFFB8BCB9),
  outline: Color(0xFF898D8B),
  outlineVariant: Color(0xFF5B5F5C),
);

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
