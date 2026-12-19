import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:material_ui/material_ui.dart';

/// ウィンドウのタイトルバー（bitsdojo_window の独自フレーム）。ドラッグで移動、右端に最小化・最大化・閉じる。
///
/// 旧 `lib/widgets/custom_titlebar.dart` を Material の配色に合わせて置き換えたもの。
class WindowTitleBar extends StatelessWidget {
  const WindowTitleBar({super.key, required this.title, this.trailing, this.onClose});

  final String title;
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
            child: MoveWindow(
              child: Padding(
                padding: const EdgeInsets.only(left: 20),
                child: Row(
                  children: [
                    Icon(Icons.keyboard_alt_rounded, size: 20, color: scheme.primary),
                    const SizedBox(width: 10),
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            ),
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
