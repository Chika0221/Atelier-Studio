import 'package:material_ui/material_ui.dart';

import '../../../app/agent_scope.dart';
import '../../../features/keymap/keymap_history.dart';
import '../agent_controller.dart';

/// タイトルバーの承認待ち件数。押すと承認ダイアログを開く。0 件のときは何も出さない。
class PendingCountChip extends StatelessWidget {
  const PendingCountChip({super.key, required this.count, required this.onPressed});
  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return const SizedBox.shrink();
    final c = AgentColors.of(Theme.of(context).colorScheme.brightness);
    return Tooltip(
      message: 'AI の変更の承認待ち。押して確認します',
      child: Material(
        color: c.accent,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.smart_toy_rounded, size: 16, color: c.onAccent),
                const SizedBox(width: 6),
                Text(
                  '承認待ち $count',
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: c.onAccent, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 「AI が n 件変更」バナー。［元に戻す］と閉じる。
class AgentBannerBar extends StatelessWidget {
  const AgentBannerBar({super.key, required this.banner, required this.onUndo, required this.onDismiss});
  final AgentBanner banner;
  final VoidCallback onUndo;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = AgentColors.of(Theme.of(context).colorScheme.brightness);
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 16, 8),
      child: Material(
        color: c.accent,
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(
            children: [
              Icon(Icons.smart_toy_rounded, size: 20, color: c.onAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'AI が ${banner.count} 件変更しました（${historySourceLabel(banner.source)}）',
                  style: text.titleSmall?.copyWith(color: c.onAccent),
                ),
              ),
              TextButton(
                onPressed: onUndo,
                style: TextButton.styleFrom(foregroundColor: c.onAccent),
                child: const Text('元に戻す'),
              ),
              IconButton(
                tooltip: '閉じる',
                onPressed: onDismiss,
                color: c.onAccent,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
