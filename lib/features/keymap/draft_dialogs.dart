import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../core/keyboard/keycodes.dart';
import 'keymap_controller.dart';
import 'keymap_draft.dart';

/// ［適用］の結果をスナックバーで出す。
void showApplyOutcome(ScaffoldMessengerState messenger, ApplyOutcome outcome, Color iconColor) {
  messenger.showSnackBar(
    SnackBar(
      content: Row(
        children: [
          Icon(outcome.ok ? AppIcons.checkCircle : AppIcons.alertCircle, color: iconColor),
          const SizedBox(width: 12),
          Expanded(child: Text(outcome.message)),
        ],
      ),
    ),
  );
}

/// 下書きを確認なしで破棄・置き換えたあとに出す、［元に戻す］付きのトースト。
///
/// ［元に戻す］は画面（Widget）が破棄されたあとでも押せるので、`ref` / `context` ではなく
/// 呼び出し時に取っておいた [messenger] と [container] だけを使う。
void showDraftUndoToast(
  ScaffoldMessengerState messenger,
  ProviderContainer container,
  String message,
  KeymapDraftSnapshot snapshot,
) {
  // 直前のトースト（適用の結果など）の後ろに並ばせず、すぐ見せる
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      action: SnackBarAction(
        label: '元に戻す',
        onPressed: () {
          final failure = container.read(keymapControllerProvider.notifier).restoreDraft(snapshot);
          if (failure != null) messenger.showSnackBar(SnackBar(content: Text(failure)));
        },
      ),
    ),
  );
}

enum _LeaveChoice { apply, discard }

/// 下書きを持ったままウィンドウを閉じるときに「適用 / 破棄 / キャンセル」を聞く（画面の移動では聞かない）。
///
/// 離れてよければ `true`（下書きが無い・適用できた・破棄した）。
Future<bool> guardKeymapDraft(BuildContext context, WidgetRef ref) async {
  final st = ref.read(keymapControllerProvider);
  final draft = st.draft;
  if (draft == null || draft.isEmpty) return true;
  final messenger = ScaffoldMessenger.of(context);
  final iconColor = Theme.of(context).colorScheme.inversePrimary;
  final readOnly = st.vialMode || st.applying;

  final choice = await showDialog<_LeaveChoice>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(AppIcons.notePencil),
      title: const Text('未適用の変更があります'),
      content: Text('${draft.count} キーの変更をまだキーボードに書き込んでいません。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル')),
        TextButton(onPressed: () => Navigator.pop(ctx, _LeaveChoice.discard), child: const Text('破棄')),
        FilledButton(
          onPressed: readOnly ? null : () => Navigator.pop(ctx, _LeaveChoice.apply),
          child: const Text('適用'),
        ),
      ],
    ),
  );
  final ctrl = ref.read(keymapControllerProvider.notifier);
  switch (choice) {
    case _LeaveChoice.discard:
      ctrl.discard();
      return true;
    case _LeaveChoice.apply:
      final outcome = await ctrl.apply();
      showApplyOutcome(messenger, outcome, iconColor);
      return outcome.ok && (ref.read(keymapControllerProvider).draft?.isEmpty ?? true);
    case null:
      return false;
  }
}

/// 競合ダイアログで、先に変更した相手。
enum ConflictSource { agent, cli, other }

/// 下書きしたキーが外で変わっていたとき、どちらを残すか聞く。下書きを残すなら `true`。
///
/// `source` は先に変えた相手（AI・CLI・それ以外）。同じ選び方で、文言だけ変える。
Future<bool> askConflictChoice(
  BuildContext context,
  List<DraftConflict> conflicts,
  KeycodeTable table, {
  ConflictSource source = ConflictSource.other,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final keep = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(AppIcons.syncAlert),
      title: Text(switch (source) {
        ConflictSource.agent => 'AI が先に変更しました',
        ConflictSource.cli => 'CLI で先に変更されました',
        ConflictSource.other => '先に変更されています',
      }),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(switch (source) {
              ConflictSource.agent => '下書きしたキーを、AI が先に変更しました。どちらを残しますか？',
              ConflictSource.cli => '下書きしたキーが、CLI で先に変更されました。どちらを残しますか？',
              ConflictSource.other => '下書きしたキーが、別の場所（Vial など）で変更されました。どちらを残しますか？',
            }),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final c in conflicts)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'レイヤー ${c.key.layer} (${c.key.row}, ${c.key.col}): '
                        '下書き ${table.qmkName(c.draft)} ／ 実機 ${table.qmkName(c.newBase)}',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(switch (source) {
            ConflictSource.agent => 'AI の変更を残す',
            ConflictSource.cli => 'CLI の変更を残す',
            ConflictSource.other => '実機の値にする',
          }),
        ),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('下書きを残す')),
      ],
    ),
  );
  return keep ?? true;
}

/// ［適用］して結果をトーストで知らせる（画面のボタン・Ctrl+S・メニュー）。
Future<void> applyKeymapDraft(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final iconColor = Theme.of(context).colorScheme.inversePrimary;
  final outcome = await ref.read(keymapControllerProvider.notifier).apply();
  showApplyOutcome(messenger, outcome, iconColor);
}

/// 下書きを確認なしで破棄し、［元に戻す］付きのトーストで知らせる。破棄するものが無ければ `false`。
bool discardKeymapDraft(BuildContext context, WidgetRef ref) {
  final st = ref.read(keymapControllerProvider);
  if (!st.canDiscard) return false;
  final ctrl = ref.read(keymapControllerProvider.notifier);
  final snapshot = ctrl.snapshotDraft();
  ctrl.discard();
  if (snapshot != null) {
    showDraftUndoToast(
      ScaffoldMessenger.of(context),
      ProviderScope.containerOf(context),
      '${st.draft!.count} キーの下書きを破棄しました',
      snapshot,
    );
  }
  return true;
}
