import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:material_ui/material_ui.dart';

/// タイトル行の高さ。
const double titleRowHeight = 44;

const double _titleGap = 8;

/// タイトル行の並び: 左に [leading]（メニュー）、右に [trailing] と [end]（ウィンドウのボタン）、中央に [title]。
///
/// [title] は行の中央に置き、左右と重なるときは寄せて縮める。[trailing] は残りの幅に収まるように縮む。
/// [background]（ドラッグ領域）は行全体に敷く。[title] は押せないので、その上でもドラッグできる。
class TitleRow extends StatelessWidget {
  const TitleRow({super.key, this.background, this.leading, this.title, this.trailing, this.end});

  final Widget? background;
  final Widget? leading;
  final Widget? title;
  final Widget? trailing;
  final Widget? end;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: titleRowHeight,
    child: CustomMultiChildLayout(
      delegate: _TitleRowLayout(),
      children: [
        if (background case final child?) LayoutId(id: _Slot.background, child: child),
        if (leading case final child?) LayoutId(id: _Slot.leading, child: child),
        if (end case final child?) LayoutId(id: _Slot.end, child: child),
        if (trailing case final child?) LayoutId(id: _Slot.trailing, child: child),
        if (title case final child?)
          LayoutId(
            id: _Slot.title,
            child: IgnorePointer(child: child),
          ),
      ],
    ),
  );
}

enum _Slot { background, leading, title, trailing, end }

class _TitleRowLayout extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    Size place(_Slot slot, double maxWidth, double Function(double width) x) {
      final s = layoutChild(slot, BoxConstraints(maxWidth: maxWidth < 0 ? 0 : maxWidth, maxHeight: size.height));
      positionChild(slot, Offset(x(s.width), (size.height - s.height) / 2));
      return s;
    }

    if (hasChild(_Slot.background)) {
      layoutChild(_Slot.background, BoxConstraints.tight(size));
      positionChild(_Slot.background, Offset.zero);
    }
    final left = hasChild(_Slot.leading) ? place(_Slot.leading, size.width, (_) => 0).width : 0.0;
    final end = hasChild(_Slot.end) ? place(_Slot.end, size.width - left, (w) => size.width - w).width : 0.0;
    final trailing = hasChild(_Slot.trailing)
        ? place(_Slot.trailing, size.width - left - end, (w) => size.width - end - w).width
        : 0.0;
    if (hasChild(_Slot.title)) {
      final min = left + _titleGap;
      final max = size.width - end - trailing - _titleGap;
      // 中央が基本。重なる側があれば、空いている方へ寄せる
      place(_Slot.title, max - min, (w) {
        final centered = (size.width - w) / 2;
        if (centered + w > max) return max - w < min ? min : max - w;
        return centered < min ? min : centered;
      });
    }
  }

  @override
  bool shouldRelayout(_TitleRowLayout oldDelegate) => false;
}

/// ウィンドウのタイトルバー（bitsdojo_window の独自フレーム）。左にメニュー、中央に題名、空いた所はドラッグ領域で、右端に最小化・最大化・閉じる。
///
/// 旧 `lib/widgets/custom_titlebar.dart` を Material の配色に合わせて置き換えたもの。
class WindowTitleBar extends StatelessWidget {
  const WindowTitleBar({super.key, this.leading, this.title, this.trailing, this.onClose});

  /// ドラッグ領域の外に置く（押せるようにするため）。
  final Widget? leading;

  /// 中央の表示。ドラッグ領域の上に重ねる。
  final Widget? title;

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

    return TitleRow(
      // MoveWindow は中身を Column+Expanded に入れるので、大きさの決まった場所に敷く
      background: MoveWindow(child: const SizedBox.expand()),
      leading: leading,
      title: title,
      trailing: trailing,
      end: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MinimizeWindowButton(colors: colors),
          MaximizeWindowButton(colors: colors),
          CloseWindowButton(colors: closeColors, onPressed: onClose),
        ],
      ),
    );
  }
}
