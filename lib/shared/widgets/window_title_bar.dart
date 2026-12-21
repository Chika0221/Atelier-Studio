import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:material_ui/material_ui.dart';

/// ウィンドウのタイトルバー（bitsdojo_window の独自フレーム）。左側は空のドラッグ領域で、右端に最小化・最大化・閉じる。
///
/// 旧 `lib/widgets/custom_titlebar.dart` を Material の配色に合わせて置き換えたもの。
class WindowTitleBar extends StatelessWidget {
  const WindowTitleBar({super.key, this.trailing, this.onClose});

  final Widget? trailing;

  /// 閉じるボタンを押したとき。`null` ならすぐ閉じる（未適用の下書きを確かめたいときに渡す）。
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = WindowButtonColors(
      iconNormal: scheme.onSurfaceVariant,
      mouseOver: scheme.surfaceContainerHighest,
      mouseDown: scheme.surfaceContainerHigh,
      iconMouseOver: scheme.onSurface,
      iconMouseDown: scheme.onSurface,
    );
    final closeColors = WindowButtonColors(
      iconNormal: scheme.onSurfaceVariant,
      mouseOver: scheme.error,
      mouseDown: scheme.errorContainer,
      iconMouseOver: scheme.onError,
      iconMouseDown: scheme.onErrorContainer,
    );

    return SizedBox(
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: MoveWindow(child: const SizedBox.expand()),
          ),
          ?trailing,
          MinimizeWindowButton(colors: colors),
          MaximizeWindowButton(colors: colors),
          CloseWindowButton(colors: closeColors, onPressed: onClose),
        ],
      ),
    );
  }
}
