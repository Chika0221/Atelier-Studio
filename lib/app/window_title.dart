import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/keyboard_repository.dart';
import '../features/keymap/keymap_controller.dart';

/// タイトルバー中央の表示: 「キーボード名 ● 未適用 n」。
///
/// 未接続ならキーボード名は出さない（右の状態表示が伝える）が、下書きが残っていれば件数は出す。
/// 幅が足りないときはキーボード名を省略し、件数は残す。
class WindowTitle extends ConsumerWidget {
  const WindowTitle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(keyboardStatusProvider);
    final name = status != null && status.isConnected ? status.keyboard!.name : null;
    // ［適用］ボタンと同じ件数
    final count = ref.watch(keymapControllerProvider.select((s) => s.draft?.count ?? 0));
    final theme = Theme.of(context);
    final style = theme.textTheme.labelMedium;

    return Row(
      key: const ValueKey('window-title'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (name != null)
          Flexible(
            child: Text(name, maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: style),
          ),
        if (name != null && count > 0) const SizedBox(width: 8),
        if (count > 0)
          Semantics(
            label: '未適用の変更 $count 件',
            excludeSemantics: true,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '● ',
                    style: TextStyle(color: theme.colorScheme.primary),
                  ),
                  TextSpan(text: '未適用 $count'),
                ],
              ),
              maxLines: 1,
              softWrap: false,
              style: style,
            ),
          ),
      ],
    );
  }
}
