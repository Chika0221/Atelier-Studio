// マクロ画面の操作のうち、画面の外（メニューバー）からも呼ぶもの。
import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../data/bundle_files.dart';
import 'bundle_dialogs.dart';
import 'macros_controller.dart';

/// 結果をトーストで知らせる。
void showMacroOutcome(BuildContext context, MacroOutcome? o) {
  if (o == null || !context.mounted) return;
  final scheme = Theme.of(context).colorScheme;
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context);
  messenger.showSnackBar(
    SnackBar(
      content: Row(
        children: [
          Icon(o.ok ? AppIcons.checkCircle : AppIcons.alertCircle, color: scheme.inversePrimary),
          const SizedBox(width: 12),
          Expanded(child: Text(o.message)),
        ],
      ),
      persist: false,
      // 作ったアクションなど、結果から開くフォルダがあるときは、トーストからそのまま開ける
      action: o.folder == null
          ? null
          : SnackBarAction(
              label: 'フォルダを開く',
              onPressed: () => unawaited(() async {
                final failure = await container.read(macrosControllerProvider.notifier).openFolder(o.folder);
                if (messenger.mounted) showMacroOutcome(messenger.context, failure);
              }()),
            ),
    ),
  );
}

/// `.atpack` を選ぶ → デーモンが検証 → 確認画面（ID の重なりの選択）→ 取り込む。
Future<void> importBundle(BuildContext context, WidgetRef ref) async {
  final ctrl = ref.read(macrosControllerProvider.notifier);
  final PackPreview? preview;
  try {
    preview = await ctrl.pickPack();
  } on BundleFileException catch (e) {
    if (context.mounted) showMacroOutcome(context, MacroOutcome(ok: false, message: e.message));
    return;
  }
  if (preview == null || !context.mounted) return;
  final resolutions = await confirmImport(context, preview);
  if (resolutions == null || !context.mounted) return;
  final o = await ctrl.importPack(preview, resolutions);
  if (context.mounted) showMacroOutcome(context, o);
}

/// 保存済みのマクロ・アクションを `.atpack` に書き出す。
Future<void> exportBundle(
  BuildContext context,
  WidgetRef ref,
  String kind,
  String id, {
  bool hasUnsavedChanges = false,
}) async {
  final o = await ref
      .read(macrosControllerProvider.notifier)
      .exportBundle(kind, id, hasUnsavedChanges: hasUnsavedChanges);
  if (context.mounted) showMacroOutcome(context, o);
}
