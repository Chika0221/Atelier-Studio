import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';

/// ハイライトを角丸にした [PopupMenuItem]。
///
/// `PopupMenuItem` の `InkWell` は形を指定できず、テーマにも口が無いので、項目ごとの `Material` で切り抜く。
class AppPopupMenuItem<T> extends PopupMenuItem<T> {
  const AppPopupMenuItem({super.key, super.value, required super.child});

  @override
  PopupMenuItemState<T, AppPopupMenuItem<T>> createState() => _AppPopupMenuItemState<T>();
}

class _AppPopupMenuItemState<T> extends PopupMenuItemState<T, AppPopupMenuItem<T>> {
  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    shape: const RoundedRectangleBorder(borderRadius: AppShapes.medium),
    clipBehavior: Clip.antiAlias,
    child: super.build(context),
  );
}
